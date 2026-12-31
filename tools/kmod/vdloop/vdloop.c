/*
 * vdloop: a loop block device without the duplicate page cache, for the old Kindle kernels
 * (3.0.35 / 3.10.53 / 4.1.15) that have no LOOP_SET_DIRECT_IO.
 *
 * Copyright (C) 2026 VeraDroid contributors
 * Based on the direct-I/O idea of drivers/block/loop.c (Linux 4.4+, Ming Lei) and on the
 * bio remapping of drivers/md/dm-linear.c. Licensed under the GNU GPL version 2.
 *
 * The VeraDroid Mini system disk is an ext4 image file on vfat (/mnt/base-us), and that vfat sits on
 * loop0 over an eMMC partition. With the kernel's buffered loop every page Android reads is cached
 * three times: ext4's own copy, the image file's page cache, and the eMMC partition's page cache
 * under loop0. Upstream loop (4.4+) avoids the middle copy by doing O_DIRECT I/O on the backing file.
 * On these kernels O_DIRECT from kernel buffers does not work (no bvec iov_iter before 3.19), so
 * vdloop does what O_DIRECT on vfat does internally, once, at attach time: it asks the filesystem
 * where each block of the image lives (bmap, the same lookup fat_direct_IO's get_block makes) and
 * then sends Android's bios straight to those sectors, never touching the image file's page cache.
 *
 *  mode 1 (default): target = the block device under the vfat (loop0). Every access to the eMMC still
 *          goes through loop0 and its page cache, so it is coherent with everything else on /mnt/base-us
 *          exactly like O_DIRECT is. Removes the image-file copy (copy 2).
 *  mode 2 (lower device given and verified): the image's whole pages on the eMMC partition under loop0 (at loop0's
 *          offset) are sent straight to the partition: no copy 2, no copy 3, and loop0's worker thread is out of
 *          Android's I/O path. A partial partition page at either end of an extent also holds other vfat data that loop0
 *          may read-modify-write through the partition's page cache, so those few sectors keep going through loop0.
 *          Only accepted when sampled data read through loop0 and through the partition are identical (first and last
 *          page of up to 32 extents, at least one non-zero) and the partition's cached pages over the image could all be
 *          dropped. Otherwise attach falls back to mode 1. A flush is sent to both devices.
 *
 * Safety while attached: the image is opened read-only by the driver, write access to it is denied
 * to everybody else (ETXTBSY, like a running executable) and it is marked S_SWAPFILE, so nobody can
 * truncate, delete, grow or write it through vfat: its block map cannot change under us. On attach
 * the image's dirty pages are written back and its page cache dropped; on detach it is dropped again
 * (and in mode 2 the partition's pages over the image too), so later buffered readers (e2fsck,
 * the normal loop driver) see what vdloop wrote.
 *
 * Interface (shell friendly, no new binary needed):
 *   /sys/block/loopdN/loop/vd_attach   write "IMAGE" or "IMAGE LOWERDEV LOWEROFFSET_BYTES"
 *   /sys/block/loopdN/loop/{backing_file,offset,sizelimit,autoclear,partscan,dio}  like loop's
 *   /sys/block/loopdN/loop/{vd_mode,vd_extents}
 *   LOOP_CLR_FD / LOOP_GET_STATUS / LOOP_GET_STATUS64 ioctls, so busybox `losetup -d /dev/loopdN`
 *   and `losetup /dev/loopdN` work like on a loop device.
 * The disks are called loopdN so the VeraDroid scripts that walk /sys/block/loop* /loop/backing_file
 * find and detach them like any loop device.
 */
#include <linux/module.h>
#include <linux/version.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/fs.h>
#include <linux/file.h>
#include <linux/blkdev.h>
#include <linux/bio.h>
#include <linux/genhd.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/vmalloc.h>
#include <linux/mempool.h>
#include <linux/kthread.h>
#include <linux/wait.h>
#include <linux/sched.h>
#include <linux/buffer_head.h>
#include <linux/pagemap.h>
#include <linux/magic.h>
#include <linux/loop.h>
#include <linux/uaccess.h>
#include <linux/completion.h>
#include <linux/delay.h>

#define VD_NAME "vdloop"

#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 2, 0)
#define VD_MRF_RET int
#define VD_MRF_DONE 0
#else
#define VD_MRF_RET void
#define VD_MRF_DONE
#endif

#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 14, 0)
#define BI_SECTOR(b) ((b)->bi_sector)
#define BI_SIZE(b) ((b)->bi_size)
#define VD_SEG_DECL struct bio_vec *bvp; int vd_i
#define vd_for_each_seg(b) bio_for_each_segment(bvp, b, vd_i)
#define SEG_PAGE (bvp->bv_page)
#define SEG_OFF (bvp->bv_offset)
#define SEG_LEN (bvp->bv_len)
#else
#define BI_SECTOR(b) ((b)->bi_iter.bi_sector)
#define BI_SIZE(b) ((b)->bi_iter.bi_size)
#define VD_SEG_DECL struct bio_vec bvv; struct bvec_iter vd_it
#define vd_for_each_seg(b) bio_for_each_segment(bvv, b, vd_it)
#define SEG_PAGE (bvv.bv_page)
#define SEG_OFF (bvv.bv_offset)
#define SEG_LEN (bvv.bv_len)
#endif

/* the lower driver already ran bio_endio once (dropping bi_remaining on 3.14 - 4.2); ending it again for
 * the original owner needs the _nodec variant there */
/* VD_FORCE_INPLACE (test builds only): remap the caller's bio in place on 3.x too, the behaviour before the clone fix */
#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 14, 0) && !defined(VD_FORCE_INPLACE)
#define VD_CLONE 1
#endif
#if LINUX_VERSION_CODE >= KERNEL_VERSION(3, 14, 0) && LINUX_VERSION_CODE < KERNEL_VERSION(4, 3, 0)
#define vd_endio_again(b, e) bio_endio_nodec(b, e)
#else
#define vd_endio_again(b, e) bio_endio(b, e)
#endif

#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 10, 0)
#define VD_REL_RET int
#define VD_REL_DONE 0
#else
#define VD_REL_RET void
#define VD_REL_DONE
#endif

#ifndef MSDOS_SUPER_MAGIC
#define MSDOS_SUPER_MAGIC 0x4d44
#endif

static int max_devs = 2;
module_param(max_devs, int, 0444);
MODULE_PARM_DESC(max_devs, "number of loopdN devices (default 2)");
static int allow_lower = 1;
module_param(allow_lower, int, 0644);
MODULE_PARM_DESC(allow_lower, "accept a lower device (mode 2) at attach (default 1)");

struct vd_ext {
	sector_t fsec;	/* first sector in the image */
	sector_t psec;	/* first sector on bd */
	sector_t nr;	/* sectors */
	struct block_device *bd;	/* the vfat's device (loop0), or in mode 2 the partition under it */
};

enum { VD_FREE = 0, VD_ATTACHED, VD_DETACHING };

struct vdl {
	int idx;
	struct gendisk *disk;
	struct request_queue *q;
	struct mutex ctl;
	int state;
	int open_cnt;
	atomic_t inflight;
	wait_queue_head_t drain;

	struct file *file;		/* the image, opened read-only by us */
	struct inode *inode;
	int set_swapfile;
	struct block_device *tbdev;	/* where bios go */
	struct block_device *fsbdev;	/* the vfat's block device (loop0) */
	struct file *lower_file;	/* mode 2: the partition under loop0 */
	sector_t lower_off;		/* mode 2: loop0's offset on it, sectors */
	int mode;
	struct vd_ext *ext;
	unsigned int next;
	sector_t sectors;

	spinlock_t slow_lock;
	struct bio_list slow;
	struct task_struct *worker;
	unsigned long nslow, nfast;
#ifdef VD_DEBUG
	spinlock_t dbg_lock;
	struct list_head out;
	unsigned long bvchg, bvchg_sec;
#endif
};

static int vd_major;
static struct vdl *vdls;
static mempool_t *vd_io_pool;
static struct bio_set *vd_bs;

struct vd_io {
#ifdef VD_DEBUG
	struct list_head node;
	unsigned long t;
	sector_t sec, mapped;
	unsigned int size;
	unsigned long rw;
	int kind;		/* 0 fast to vfat dev, 1 fast to partition, 2 slow */
	unsigned long vsum;
#endif
	struct vdl *v;
	struct bio *bio;		/* the original bio */
	bio_end_io_t *end_io;
	void *priv;
	atomic_t pending;		/* slow path: children + 1 */
	int err;
};

/* ---------------------------------------------------------------- extents */

static struct vd_ext *vd_find(struct vdl *v, sector_t s)
{
	unsigned int lo = 0, hi = v->next;
	while (lo < hi) {
		unsigned int mid = (lo + hi) / 2;
		struct vd_ext *e = &v->ext[mid];
		if (s < e->fsec)
			hi = mid;
		else if (s >= e->fsec + e->nr)
			lo = mid + 1;
		else
			return e;
	}
	return NULL;
}

/* ---------------------------------------------------------------- I/O */

static void vd_put_inflight(struct vdl *v)
{
	if (atomic_dec_and_test(&v->inflight))
		wake_up(&v->drain);
}

#ifdef VD_DEBUG
static unsigned long vd_vsum(struct bio *bio)
{
	unsigned long s = bio->bi_vcnt;
	int i;
	for (i = 0; i < bio->bi_vcnt; i++)
		s = s * 31 + bio->bi_io_vec[i].bv_offset * 7 + bio->bi_io_vec[i].bv_len;
	return s;
}
static void vd_dbg_add(struct vdl *v, struct vd_io *io, struct bio *bio, sector_t mapped, int kind)
{
	unsigned long fl;
	io->t = jiffies;
	io->sec = BI_SECTOR(bio);
	io->mapped = mapped;
	io->size = BI_SIZE(bio);
	io->rw = bio->bi_rw;
	io->kind = kind;
	io->vsum = vd_vsum(bio);
	spin_lock_irqsave(&v->dbg_lock, fl);
	list_add_tail(&io->node, &v->out);
	spin_unlock_irqrestore(&v->dbg_lock, fl);
}
static void vd_dbg_del(struct vdl *v, struct vd_io *io)
{
	unsigned long fl;
	spin_lock_irqsave(&v->dbg_lock, fl);
	list_del(&io->node);
	spin_unlock_irqrestore(&v->dbg_lock, fl);
}
#else
#define vd_dbg_add(v, io, bio, m, k) do { } while (0)
#define vd_dbg_del(v, io) do { } while (0)
#endif

#ifndef VD_CLONE
static void vd_fast_end(struct bio *bio, int err)
{
	struct vd_io *io = bio->bi_private;
	struct vdl *v = io->v;

	vd_dbg_del(v, io);
#ifdef VD_DEBUG
	if (vd_vsum(bio) != io->vsum) {
		v->bvchg++;
		v->bvchg_sec = io->sec;
	}
#endif
	bio->bi_end_io = io->end_io;
	bio->bi_private = io->priv;
	mempool_free(io, vd_io_pool);
	vd_endio_again(bio, err);
	vd_put_inflight(v);
}
#endif

#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 7, 0)
/* before 3.7 a bio from a private bio_set has to say how to free itself */
static void vd_bio_destructor(struct bio *b)
{
	bio_free(b, vd_bs);
}
#endif

#ifdef VD_CLONE
static void vd_clone_end(struct bio *c, int err)
{
	struct vd_io *io = c->bi_private;
	struct vdl *v = io->v;
	struct bio *bio = io->bio;

	if (!err && !test_bit(BIO_UPTODATE, &c->bi_flags))
		err = -EIO;
	bio_put(c);
	vd_dbg_del(v, io);
#ifdef VD_DEBUG
	if (vd_vsum(bio) != io->vsum) {
		v->bvchg++;
		v->bvchg_sec = io->sec;
	}
#endif
	mempool_free(io, vd_io_pool);
	bio_endio(bio, err);
	vd_put_inflight(v);
}
#endif

static void vd_slow_child_end(struct bio *child, int err)
{
	struct vd_io *io = child->bi_private;
	struct vdl *v = io->v;

	if (err)
		io->err = err;
	else if (!test_bit(BIO_UPTODATE, &child->bi_flags))
		io->err = -EIO;
	bio_put(child);
	if (atomic_dec_and_test(&io->pending)) {
		struct bio *bio = io->bio;
		int e = io->err;
		vd_dbg_del(v, io);
		mempool_free(io, vd_io_pool);
		bio_endio(bio, e);
		vd_put_inflight(v);
	}
}

/* a bio that crosses an extent boundary (rare: our merge_bvec_fn keeps normal bios inside one extent).
 * Runs in the worker thread, so its children are dispatched immediately instead of queueing up on the
 * submitter's bio_list while it waits for mempool entries (3.x has no bioset rescuer). */
static void vd_slow_one(struct vdl *v, struct bio *bio)
{
	struct vd_io *io;
	sector_t s = BI_SECTOR(bio);
	unsigned long rw = bio->bi_rw;
	VD_SEG_DECL;

	if (rw & REQ_FLUSH) {
		/* mode 2 writes reach both the partition (whole pages) and loop0 (partial pages at extent ends) */
		int r = blkdev_issue_flush(v->fsbdev, GFP_NOIO, NULL);
		if (!r && v->tbdev != v->fsbdev)
			r = blkdev_issue_flush(v->tbdev, GFP_NOIO, NULL);
		if (r) {
			bio_endio(bio, r);
			vd_put_inflight(v);
			return;
		}
		rw &= ~REQ_FLUSH;
	}
	io = mempool_alloc(vd_io_pool, GFP_NOIO);
	io->v = v;
	io->bio = bio;
	io->err = 0;
	atomic_set(&io->pending, 1);
	vd_dbg_add(v, io, bio, 0, 2);
	vd_for_each_seg(bio) {
		unsigned int off = SEG_OFF, len = SEG_LEN;
		struct page *pg = SEG_PAGE;
		while (len) {
			struct vd_ext *e = vd_find(v, s);
			unsigned int n;
			struct bio *c;
			if (!e) {
				io->err = -EIO;
				goto out;
			}
			n = len;
			if ((sector_t)(n >> 9) > e->fsec + e->nr - s)
				n = (unsigned int)(e->fsec + e->nr - s) << 9;
			c = bio_alloc_bioset(GFP_NOIO, 1, vd_bs);
#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 7, 0)
			c->bi_destructor = vd_bio_destructor;
#endif
			c->bi_bdev = e->bd;
			BI_SECTOR(c) = e->psec + (s - e->fsec);
			c->bi_end_io = vd_slow_child_end;
			c->bi_private = io;
			if (bio_add_page(c, pg, n, off) != n) {
				bio_put(c);
				io->err = -EIO;
				goto out;
			}
			atomic_inc(&io->pending);
			submit_bio(rw & ~REQ_FLUSH, c);
			v->nslow++;
			off += n;
			len -= n;
			s += n >> 9;
		}
	}
out:
	if (atomic_dec_and_test(&io->pending)) {
		int e = io->err;
		vd_dbg_del(v, io);
		mempool_free(io, vd_io_pool);
		bio_endio(bio, e);
		vd_put_inflight(v);
	}
}

static int vd_worker(void *data)
{
	struct vdl *v = data;

	while (!kthread_should_stop()) {
		struct bio *bio;
		set_current_state(TASK_INTERRUPTIBLE);
		spin_lock_irq(&v->slow_lock);
		bio = bio_list_pop(&v->slow);
		spin_unlock_irq(&v->slow_lock);
		if (!bio) {
			schedule();
			continue;
		}
		__set_current_state(TASK_RUNNING);
		vd_slow_one(v, bio);
	}
	__set_current_state(TASK_RUNNING);
	return 0;
}

static VD_MRF_RET vd_make_request(struct request_queue *q, struct bio *bio)
{
	struct vdl *v = q->queuedata;
	sector_t s = BI_SECTOR(bio);
	unsigned int size = BI_SIZE(bio);
	struct vd_ext *e;
	struct vd_io *io;

	atomic_inc(&v->inflight);
	smp_mb();
	if (unlikely(v->state != VD_ATTACHED)) {
		bio_endio(bio, -ENXIO);
		vd_put_inflight(v);
		return VD_MRF_DONE;
	}
	if (unlikely((bio->bi_rw & REQ_FLUSH) && v->tbdev != v->fsbdev)) {
		/* mode 2: a flush has to reach both devices (rare: the system disk is mounted barrier=0 here) */
		unsigned long fl;
		spin_lock_irqsave(&v->slow_lock, fl);
		bio_list_add(&v->slow, bio);
		spin_unlock_irqrestore(&v->slow_lock, fl);
		wake_up_process(v->worker);
		return VD_MRF_DONE;
	}
	if (size == 0) {		/* empty flush: hand it to the target as it is */
		e = NULL;
	} else {
		e = vd_find(v, s);
		if (unlikely(!e)) {
			bio_endio(bio, -EIO);
			vd_put_inflight(v);
			return VD_MRF_DONE;
		}
		if (unlikely((sector_t)(size >> 9) > e->fsec + e->nr - s)) {
			unsigned long fl;
			spin_lock_irqsave(&v->slow_lock, fl);
			bio_list_add(&v->slow, bio);
			spin_unlock_irqrestore(&v->slow_lock, fl);
			wake_up_process(v->worker);
			return VD_MRF_DONE;
		}
	}
	io = mempool_alloc(vd_io_pool, GFP_NOIO);
	io->v = v;
	vd_dbg_add(v, io, bio, e ? e->psec + (s - e->fsec) : 0, e && e->bd != v->fsbdev);
#ifdef VD_CLONE
	{
		/* Before immutable biovecs (3.14) the driver that completes a bio advances it in place: bi_idx, and bv_offset /
		 * bv_len of a vec it completed only partly (mmc completing a request in pieces). ext4 on 3.10 then reads
		 * bv_offset / bv_len in its completion to see which buffers of the page were written: on a changed vec it never
		 * ends the page's writeback, and sync / umount hang for ever (KT3 3.10.53 emulator, props.orig). So the caller's
		 * bio is never sent down here: a clone is (device-mapper does the same on these kernels). */
		struct bio *c = bio_alloc_bioset(GFP_NOIO, bio->bi_max_vecs, vd_bs);
		__bio_clone(c, bio);
#if LINUX_VERSION_CODE < KERNEL_VERSION(3, 7, 0)
		c->bi_destructor = vd_bio_destructor;
#endif
		io->bio = bio;
		c->bi_end_io = vd_clone_end;
		c->bi_private = io;
		c->bi_bdev = e ? e->bd : v->tbdev;
		if (e)
			BI_SECTOR(c) = e->psec + (s - e->fsec);
		v->nfast++;
		generic_make_request(c);
		return VD_MRF_DONE;
	}
#else
	io->end_io = bio->bi_end_io;
	io->priv = bio->bi_private;
	bio->bi_end_io = vd_fast_end;
	bio->bi_private = io;
	bio->bi_bdev = e ? e->bd : v->tbdev;
	if (e)
		BI_SECTOR(bio) = e->psec + (s - e->fsec);
#endif
	v->nfast++;
	generic_make_request(bio);
	return VD_MRF_DONE;
}

/* keep bios built with bio_add_page inside one extent, so they take the remap fast path */
static int vd_merge_bvec(struct request_queue *q, struct bvec_merge_data *bvm, struct bio_vec *bv)
{
	struct vdl *v = q->queuedata;
	struct vd_ext *e;
	sector_t room;
	long max;

	if (v->state != VD_ATTACHED)
		return bv->bv_len;
	e = vd_find(v, bvm->bi_sector);
	if (!e)
		return bvm->bi_size ? 0 : bv->bv_len;
	room = e->fsec + e->nr - bvm->bi_sector;
	if (room > (1U << 22))
		return bv->bv_len;
	max = ((long)room << 9) - (long)bvm->bi_size;
	if (max < 0)
		max = 0;
	if (max <= bv->bv_len && bvm->bi_size == 0)
		return bv->bv_len;	/* the first page always fits (a split bio is handled by the worker) */
	return max < bv->bv_len ? max : bv->bv_len;
}

/* ---------------------------------------------------------------- helpers */

static int vd_deny_write(struct inode *inode)
{
	int c;
	do {
		c = atomic_read(&inode->i_writecount);
		if (c > 0)
			return -ETXTBSY;
	} while (atomic_cmpxchg(&inode->i_writecount, c, c - 1) != c);
	return 0;
}

static int vd_nonzero(const void *p)
{
	const unsigned long *w = p;
	unsigned int i;
	for (i = 0; i < PAGE_SIZE / sizeof(*w); i++)
		if (w[i])
			return 1;
	return 0;
}

struct vd_sync {
	struct completion done;
	int err;
};

static void vd_sync_end(struct bio *b, int err)
{
	struct vd_sync *s = b->bi_private;
	s->err = err ? err : (test_bit(BIO_UPTODATE, &b->bi_flags) ? 0 : -EIO);
	complete(&s->done);
}

static int vd_read_page(struct block_device *bd, sector_t sec, struct page *pg)
{
	struct bio *b = bio_alloc(GFP_KERNEL, 1);
	struct vd_sync s;
	if (!b)
		return -ENOMEM;
	init_completion(&s.done);
	b->bi_bdev = bd;
	BI_SECTOR(b) = sec;
	b->bi_private = &s;
	b->bi_end_io = vd_sync_end;
	if (bio_add_page(b, pg, PAGE_SIZE, 0) != PAGE_SIZE) {
		bio_put(b);
		return -EIO;
	}
	submit_bio(READ, b);
	wait_for_completion(&s.done);
	bio_put(b);
	return s.err;
}

static int vd_invalidate(struct address_space *m, pgoff_t a, pgoff_t b)
{
	int i, r = 0;
	for (i = 0; i < 5; i++) {
		r = invalidate_inode_pages2_range(m, a, b);
		if (!r)
			return 0;
		msleep(20);
	}
	return r;
}

static int vd_invalidate_lower(struct vdl *v)
{
	struct address_space *m = v->lower_file->f_mapping;
	unsigned int i;
	int r = 0;
	for (i = 0; i < v->next; i++) {
		pgoff_t a = (pgoff_t)(v->ext[i].psec >> (PAGE_SHIFT - 9));
		pgoff_t b = (pgoff_t)((v->ext[i].psec + v->ext[i].nr - 1) >> (PAGE_SHIFT - 9));
		int x;
		if (v->ext[i].bd == v->fsbdev)
			continue;
		x = vd_invalidate(m, a, b);
		if (x)
			r = x;
	}
	return r;
}

/* the image's block map, merged into extents of the target device (sectors) */
static int vd_map(struct vdl *v)
{
	struct inode *inode = v->inode;
	struct super_block *sb = inode->i_sb;
	unsigned int bits = inode->i_blkbits, step = 1, cap = 64, iter = 0;
	sector_t nblk = (sector_t)(i_size_read(inode) >> bits), b;
	struct vd_ext *ext;

	if (bits < 9 || bits > PAGE_SHIFT)
		return -EINVAL;
	if (sb->s_magic == MSDOS_SUPER_MAGIC) {
		/* vfat: one bmap per cluster (clusters are contiguous); cluster size from the boot sector */
		struct buffer_head *bh = __bread(sb->s_bdev, 0, sb->s_blocksize);
		if (bh) {
			const u8 *p = bh->b_data;
			unsigned int bps = p[11] | (p[12] << 8), spc = p[13];
			unsigned int cl = bps * spc;
			if (bps >= 512 && spc && !(spc & (spc - 1)) && !(bps & (bps - 1)) && cl >= (1U << bits))
				step = cl >> bits;
			brelse(bh);
		}
	}
	ext = vmalloc(cap * sizeof(*ext));
	if (!ext)
		return -ENOMEM;
	v->next = 0;
	for (b = 0; b < nblk; b += step) {
		unsigned int n = step;
		sector_t p, q;
		if ((sector_t)n > nblk - b)
			n = (unsigned int)(nblk - b);
		p = bmap(inode, b);
		if (!p)
			goto hole;
		if (n > 1) {
			q = bmap(inode, b + n - 1);
			if (q != p + n - 1) {
				/* not contiguous inside what we took for a cluster: map block by block */
				unsigned int k;
				for (k = 0; k < n; k++) {
					sector_t pk = bmap(inode, b + k);
					struct vd_ext *l;
					if (!pk)
						goto hole;
					l = v->next ? &ext[v->next - 1] : NULL;
					if (l && l->fsec + l->nr == ((b + k) << (bits - 9)) && l->psec + l->nr == (pk << (bits - 9))) {
						l->nr += 1U << (bits - 9);
						continue;
					}
					if (v->next == cap) {
						struct vd_ext *x = vmalloc(cap * 2 * sizeof(*ext));
						if (!x) { vfree(ext); return -ENOMEM; }
						memcpy(x, ext, cap * sizeof(*ext));
						vfree(ext); ext = x; cap *= 2;
					}
					ext[v->next].fsec = (b + k) << (bits - 9);
					ext[v->next].psec = pk << (bits - 9);
					ext[v->next].nr = 1U << (bits - 9);
					ext[v->next].bd = sb->s_bdev;
					v->next++;
				}
				continue;
			}
		}
		{
			struct vd_ext *l = v->next ? &ext[v->next - 1] : NULL;
			sector_t fs = b << (bits - 9), ps = p << (bits - 9), ns = (sector_t)n << (bits - 9);
			if (l && l->fsec + l->nr == fs && l->psec + l->nr == ps) {
				l->nr += ns;
			} else {
				if (v->next == cap) {
					struct vd_ext *x = vmalloc(cap * 2 * sizeof(*ext));
					if (!x) { vfree(ext); return -ENOMEM; }
					memcpy(x, ext, cap * sizeof(*ext));
					vfree(ext); ext = x; cap *= 2;
				}
				ext[v->next].fsec = fs;
				ext[v->next].psec = ps;
				ext[v->next].nr = ns;
				ext[v->next].bd = sb->s_bdev;
				v->next++;
			}
		}
		if (!(++iter & 1023))
			cond_resched();
	}
	v->ext = ext;
	return 0;
hole:
	vfree(ext);
	printk(KERN_ERR VD_NAME ": image has a hole at block %llu, not attaching\n", (unsigned long long)b);
	return -EINVAL;
}

/* ---------------------------------------------------------------- attach / detach */

static void vd_release_backing(struct vdl *v)
{
	if (v->ext) {
		vfree(v->ext);
		v->ext = NULL;
	}
	v->next = 0;
	if (v->lower_file) {
		fput(v->lower_file);
		v->lower_file = NULL;
	}
	if (v->file) {
		if (v->set_swapfile) {
			mutex_lock(&v->inode->i_mutex);
			v->inode->i_flags &= ~S_SWAPFILE;
			mutex_unlock(&v->inode->i_mutex);
			v->set_swapfile = 0;
		}
		atomic_inc(&v->inode->i_writecount);	/* allow_write_access */
		fput(v->file);
		v->file = NULL;
		v->inode = NULL;
	}
	v->tbdev = NULL;
	v->fsbdev = NULL;
	v->mode = 0;
	v->sectors = 0;
}

static int vd_try_lower(struct vdl *v, const char *path, unsigned long long off)
{
	const sector_t P = PAGE_SIZE >> 9;
	struct file *lf;
	struct inode *li;
	struct block_device *lb;
	struct page *a = NULL, *b = NULL;
	struct vd_ext *nx = NULL, *old;
	unsigned int i, n = 0, oldn, checked = 0, nonzero = 0, nlow = 0, step;
	sector_t lo = (sector_t)(off >> 9), direct = 0, psz;
	int r;

	if (off & 511)
		return -EINVAL;
	lf = filp_open(path, O_RDWR | O_LARGEFILE, 0);
	if (IS_ERR(lf))
		return PTR_ERR(lf);
	li = lf->f_mapping->host;
	if (!S_ISBLK(li->i_mode)) {
		fput(lf);
		return -ENOTBLK;
	}
	lb = I_BDEV(li);
	if (bdev_logical_block_size(lb) != 512 || lb == v->fsbdev) {
		fput(lf);
		return -EINVAL;
	}
	psz = (sector_t)(i_size_read(li) >> 9);
	/* Split every extent. The whole partition pages in its middle belong to the image alone: they go straight to the
	 * partition. A partial page at either end shares its page with other vfat data, which loop0 may read-modify-write
	 * through the partition's page cache: those sectors keep going through loop0, so they stay coherent with it. */
	r = -ENOMEM;
	nx = vmalloc(v->next * 3 * sizeof(*nx));
	if (!nx)
		goto out;
	for (i = 0; i < v->next; i++) {
		struct vd_ext *e = &v->ext[i];
		sector_t ps = e->psec + lo, pe = ps + e->nr;
		sector_t ma = (ps + P - 1) & ~(P - 1), mb = pe & ~(P - 1);
		if (pe > psz) {
			printk(KERN_WARNING VD_NAME ": extent %u lies beyond the end of %s, staying in mode 1\n", i, path);
			r = -EINVAL;
			goto out;
		}
		if (mb <= ma) {
			nx[n++] = *e;
			continue;
		}
		if (ma > ps) {
			nx[n] = *e;
			nx[n].nr = ma - ps;
			n++;
		}
		nx[n].fsec = e->fsec + (ma - ps);
		nx[n].psec = ma;
		nx[n].nr = mb - ma;
		nx[n].bd = lb;
		n++;
		nlow++;
		direct += mb - ma;
		if (pe > mb) {
			nx[n].fsec = e->fsec + (mb - ps);
			nx[n].psec = e->psec + (mb - ps);
			nx[n].nr = pe - mb;
			nx[n].bd = v->fsbdev;
			n++;
		}
	}
	r = -EINVAL;
	if (!nlow)
		goto out;
	/* push loop0's dirty data down to the partition, then compare samples read both ways */
	r = blkdev_issue_flush(v->fsbdev, GFP_KERNEL, NULL);
	if (r)
		goto out;
	r = filemap_write_and_wait(lf->f_mapping);
	if (r)
		goto out;
	a = alloc_page(GFP_KERNEL);
	b = alloc_page(GFP_KERNEL);
	r = -ENOMEM;
	if (!a || !b)
		goto out;
	step = nlow > 32 ? nlow / 32 : 1;
	for (i = 0, nlow = 0; i < n; i++) {
		sector_t pick[2];
		int k;
		if (nx[i].bd != lb || (nlow++ % step))
			continue;
		pick[0] = nx[i].psec;
		pick[1] = nx[i].psec + nx[i].nr - P;
		for (k = 0; k < 2; k++) {
			r = vd_read_page(v->fsbdev, pick[k] - lo, a);
			if (!r)
				r = vd_read_page(lb, pick[k], b);
			if (r)
				goto out;
			if (memcmp(page_address(a), page_address(b), PAGE_SIZE)) {
				printk(KERN_WARNING VD_NAME ": data at %s sector %llu differs from the vfat device, staying in mode 1\n",
				       path, (unsigned long long)pick[k]);
				r = -EIO;
				goto out;
			}
			if (vd_nonzero(page_address(a)))
				nonzero++;
			checked++;
		}
	}
	if (!nonzero) {
		printk(KERN_WARNING VD_NAME ": only zero samples, cannot verify %s, staying in mode 1\n", path);
		r = -EIO;
		goto out;
	}
	/* drop the partition's cached pages over the image's whole pages: from now on they would be stale */
	old = v->ext;
	oldn = v->next;
	v->ext = nx;
	v->next = n;
	v->lower_file = lf;
	r = vd_invalidate_lower(v);
	if (r) {
		v->ext = old;
		v->next = oldn;
		v->lower_file = NULL;
		printk(KERN_WARNING VD_NAME ": cached pages of %s over the image are busy (%d), staying in mode 1\n", path, r);
		goto out;
	}
	vfree(old);
	nx = NULL;
	lf = NULL;
	v->lower_off = lo;
	printk(KERN_INFO VD_NAME ": mode 2 verified on %s +%llu: %llu of %llu MB direct, %u extents, %u samples\n", path, off,
	       (unsigned long long)(direct >> 11), (unsigned long long)(i_size_read(v->inode) >> 20), n, checked);
out:
	if (a)
		__free_page(a);
	if (b)
		__free_page(b);
	if (nx)
		vfree(nx);
	if (lf)
		fput(lf);
	return r;
}

static int vd_attach(struct vdl *v, const char *path, const char *lower, unsigned long long loff)
{
	struct file *f;
	struct inode *inode;
	struct request_queue *tq;
	int r;

	/* every refusal says why in the kernel log: user diagnostics only carry dmesg and the host's one line */
	if (v->state != VD_FREE || v->open_cnt) {
		printk(KERN_WARNING VD_NAME ": %s busy (state %d, open %d), not attaching %s\n", v->disk->disk_name,
		       v->state, v->open_cnt, path);
		return -EBUSY;
	}
	f = filp_open(path, O_RDONLY | O_LARGEFILE, 0);
	if (IS_ERR(f)) {
		printk(KERN_WARNING VD_NAME ": cannot open %s (%ld)\n", path, PTR_ERR(f));
		return PTR_ERR(f);
	}
	inode = f->f_mapping->host;
	r = -EINVAL;
	if (!S_ISREG(inode->i_mode) || !inode->i_sb->s_bdev || !inode->i_mapping->a_ops->bmap) {
		printk(KERN_WARNING VD_NAME ": %s is not a regular file on a block device filesystem with bmap\n", path);
		fput(f);
		return r;
	}
	if (!i_size_read(inode) || (i_size_read(inode) & (PAGE_SIZE - 1))) {
		printk(KERN_WARNING VD_NAME ": %s size %lld is not a non-zero multiple of %lu\n", path,
		       (long long)i_size_read(inode), PAGE_SIZE);
		fput(f);
		return r;
	}
	r = vd_deny_write(inode);
	if (r) {
		printk(KERN_WARNING VD_NAME ": %s is open for writing elsewhere\n", path);
		fput(f);
		return r;
	}
	v->file = f;
	v->inode = inode;
	mutex_lock(&inode->i_mutex);
	if (!IS_SWAPFILE(inode)) {
		inode->i_flags |= S_SWAPFILE;	/* no truncate / unlink while we own its blocks */
		v->set_swapfile = 1;
	}
	mutex_unlock(&inode->i_mutex);
	v->fsbdev = inode->i_sb->s_bdev;
	v->tbdev = v->fsbdev;
	v->mode = 1;
	r = filemap_write_and_wait(inode->i_mapping);
	if (!r)
		r = vd_invalidate(inode->i_mapping, 0, -1);
	if (r) {
		printk(KERN_WARNING VD_NAME ": cannot drop the page cache of %s (%d)\n", path, r);
		goto fail;
	}
	r = vd_map(v);
	if (r)
		goto fail;
	{
		unsigned int i;
		for (i = 0; i < v->next; i++)
			if ((v->ext[i].fsec | v->ext[i].nr) & ((PAGE_SIZE >> 9) - 1)) {
				printk(KERN_WARNING VD_NAME ": extent %u of %s is not page aligned in the file\n", i, path);
				r = -EINVAL;
				goto fail;
			}
	}
	if (lower && *lower && allow_lower) {
		if (!vd_try_lower(v, lower, loff)) {
			v->tbdev = I_BDEV(v->lower_file->f_mapping->host);
			v->mode = 2;
		}
	}
	v->sectors = (sector_t)(i_size_read(inode) >> 9);
	tq = bdev_get_queue(v->tbdev);
	blk_set_default_limits(&v->q->limits);
	blk_queue_stack_limits(v->q, tq);
	if (v->tbdev != v->fsbdev) {
		struct request_queue *fq = bdev_get_queue(v->fsbdev);
		blk_queue_stack_limits(v->q, fq);
		if (fq->merge_bvec_fn)
			blk_queue_max_hw_sectors(v->q, PAGE_SIZE >> 9);
	}
	blk_queue_logical_block_size(v->q, 512);
	if (tq->merge_bvec_fn)
		blk_queue_max_hw_sectors(v->q, PAGE_SIZE >> 9);
	set_capacity(v->disk, v->sectors);
	smp_wmb();
	v->state = VD_ATTACHED;
	printk(KERN_INFO VD_NAME ": %s: %s, %llu MB, %u extents, mode %d\n", v->disk->disk_name, path,
	       (unsigned long long)(v->sectors >> 11), v->next, v->mode);
	return 0;
fail:
	vd_release_backing(v);
	return r;
}

static int vd_detach(struct vdl *v, struct block_device *bdev)
{
	int r;

	if (v->state != VD_ATTACHED)
		return -ENXIO;
	if (v->open_cnt > 1)
		return -EBUSY;
	if (bdev)
		sync_blockdev(bdev);
	v->state = VD_DETACHING;
	smp_mb();
	wait_event(v->drain, atomic_read(&v->inflight) == 0);
	blkdev_issue_flush(v->tbdev, GFP_KERNEL, NULL);
	/* anybody's buffered reads of the image (vfat page cache, or in mode 2 the partition's) may hold
	 * pages older than what we wrote: drop them before the image is used the normal way again */
	r = vd_invalidate(v->inode->i_mapping, 0, -1);
	if (r)
		printk(KERN_ERR VD_NAME ": %s: could not drop stale image pages (%d)\n", v->disk->disk_name, r);
	if (v->mode == 2) {
		r = vd_invalidate_lower(v);
		if (r)
			printk(KERN_ERR VD_NAME ": %s: could not drop stale partition pages (%d)\n", v->disk->disk_name, r);
	}
	printk(KERN_INFO VD_NAME ": %s detached (fast %lu, split %lu)\n", v->disk->disk_name, v->nfast, v->nslow);
	set_capacity(v->disk, 0);
	if (bdev) {
		invalidate_bdev(bdev);
		bd_set_size(bdev, 0);
	}
	vd_release_backing(v);
	v->nfast = v->nslow = 0;
	v->state = VD_FREE;
	return 0;
}

/* ---------------------------------------------------------------- block_device_operations */

static int vd_open(struct block_device *bdev, fmode_t mode)
{
	struct vdl *v = bdev->bd_disk->private_data;
	mutex_lock(&v->ctl);
	v->open_cnt++;
	mutex_unlock(&v->ctl);
	return 0;
}

static VD_REL_RET vd_release(struct gendisk *disk, fmode_t mode)
{
	struct vdl *v = disk->private_data;
	mutex_lock(&v->ctl);
	v->open_cnt--;
	mutex_unlock(&v->ctl);
	return VD_REL_DONE;
}

static void vd_fill_status64(struct vdl *v, struct loop_info64 *i)
{
	char *buf, *p;
	memset(i, 0, sizeof(*i));
	i->lo_number = v->idx;
	i->lo_device = huge_encode_dev(v->fsbdev->bd_dev);
	i->lo_inode = v->inode->i_ino;
	i->lo_rdevice = huge_encode_dev(v->tbdev->bd_dev);
	buf = (char *)__get_free_page(GFP_KERNEL);
	if (buf) {
		p = d_path(&v->file->f_path, buf, PAGE_SIZE);
		if (!IS_ERR(p))
			strlcpy((char *)i->lo_file_name, p, LO_NAME_SIZE);
		free_page((unsigned long)buf);
	}
}

static int vd_ioctl(struct block_device *bdev, fmode_t mode, unsigned int cmd, unsigned long arg)
{
	struct vdl *v = bdev->bd_disk->private_data;
	struct loop_info64 i64;
	int r;

	mutex_lock(&v->ctl);
	switch (cmd) {
	case LOOP_CLR_FD:
		r = vd_detach(v, bdev);
		break;
	case LOOP_GET_STATUS64:
		r = -ENXIO;
		if (v->state != VD_ATTACHED)
			break;
		vd_fill_status64(v, &i64);
		r = copy_to_user((void __user *)arg, &i64, sizeof(i64)) ? -EFAULT : 0;
		break;
	case LOOP_GET_STATUS: {
		struct loop_info o;
		r = -ENXIO;
		if (v->state != VD_ATTACHED)
			break;
		vd_fill_status64(v, &i64);
		memset(&o, 0, sizeof(o));
		o.lo_number = i64.lo_number;
		o.lo_device = i64.lo_device;
		o.lo_inode = i64.lo_inode;
		o.lo_rdevice = i64.lo_rdevice;
		memcpy(o.lo_name, i64.lo_file_name, LO_NAME_SIZE);
		r = copy_to_user((void __user *)arg, &o, sizeof(o)) ? -EFAULT : 0;
		break;
	}
	case LOOP_SET_FD:
	case LOOP_CHANGE_FD:
	case LOOP_SET_STATUS:
	case LOOP_SET_STATUS64:
		r = -EOPNOTSUPP;	/* attach through /sys/block/loopdN/loop/vd_attach */
		break;
	default:
		r = -ENOTTY;
	}
	mutex_unlock(&v->ctl);
	return r;
}

static const struct block_device_operations vd_fops = {
	.owner = THIS_MODULE,
	.open = vd_open,
	.release = vd_release,
	.ioctl = vd_ioctl,
};

/* ---------------------------------------------------------------- sysfs */

static struct vdl *dev_vdl(struct device *dev)
{
	return dev_to_disk(dev)->private_data;
}

static ssize_t vd_show_backing(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct vdl *v = dev_vdl(dev);
	ssize_t r = 0;
	mutex_lock(&v->ctl);
	if (v->state == VD_ATTACHED) {
		char *p = d_path(&v->file->f_path, buf, PAGE_SIZE - 1);
		if (IS_ERR(p))
			r = PTR_ERR(p);
		else {
			r = strlen(p);
			memmove(buf, p, r);
			buf[r++] = '\n';
		}
	}
	mutex_unlock(&v->ctl);
	return r;
}

static ssize_t vd_show_zero(struct device *dev, struct device_attribute *attr, char *buf)
{
	return sprintf(buf, "0\n");
}

static ssize_t vd_show_dio(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct vdl *v = dev_vdl(dev);
	/* 1 = no duplicate copies at all (mode 2). In mode 1 the partition under the vfat still caches
	 * what we read through it, so the host's dedup keeps dropping that one */
	return sprintf(buf, "%d\n", v->state == VD_ATTACHED && v->mode == 2);
}

static ssize_t vd_show_mode(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct vdl *v = dev_vdl(dev);
	return sprintf(buf, "%d\n", v->state == VD_ATTACHED ? v->mode : 0);
}

static ssize_t vd_show_extents(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct vdl *v = dev_vdl(dev);
	return sprintf(buf, "%u fast=%lu split=%lu\n", v->state == VD_ATTACHED ? v->next : 0, v->nfast, v->nslow);
}

static ssize_t vd_show_debug(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct vdl *v = dev_vdl(dev);
	ssize_t n;
	unsigned long fl;
	int slow = 0;
	struct bio *b;
	spin_lock_irqsave(&v->slow_lock, fl);
	for (b = v->slow.head; b; b = b->bi_next)
		slow++;
	spin_unlock_irqrestore(&v->slow_lock, fl);
	n = sprintf(buf, "inflight=%d queued_slow=%d fast=%lu split=%lu\n", atomic_read(&v->inflight), slow, v->nfast, v->nslow);
#ifdef VD_DEBUG
	n += sprintf(buf + n, "bvec_changed=%lu last_sec=%lu\n", v->bvchg, v->bvchg_sec);
	{
		struct vd_io *io;
		spin_lock_irqsave(&v->dbg_lock, fl);
		list_for_each_entry(io, &v->out, node) {
			if (n > PAGE_SIZE - 200)
				break;
			n += sprintf(buf + n, "kind=%d sec=%llu ->%llu size=%u rw=%lx age=%lums pending=%d\n", io->kind,
				     (unsigned long long)io->sec, (unsigned long long)io->mapped, io->size, io->rw,
				     (jiffies - io->t) * 1000 / HZ, io->kind == 2 ? atomic_read(&io->pending) : -1);
		}
		spin_unlock_irqrestore(&v->dbg_lock, fl);
	}
#endif
	return n;
}

static ssize_t vd_store_attach(struct device *dev, struct device_attribute *attr, const char *buf, size_t count)
{
	struct vdl *v = dev_vdl(dev);
	char *s, *p, *img, *low = NULL, *offs = NULL;
	unsigned long long off = 0;
	int r;

	s = kstrndup(buf, count, GFP_KERNEL);
	if (!s)
		return -ENOMEM;
	p = strim(s);
	img = strsep(&p, " \t");
	if (p) {
		p = skip_spaces(p);
		low = strsep(&p, " \t");
		if (p)
			offs = skip_spaces(p);
	}
	r = -EINVAL;
	if (!img || !*img || (low && !offs))
		goto out;
	if (offs && kstrtoull(strim(offs), 10, &off))
		goto out;
	mutex_lock(&v->ctl);
	r = vd_attach(v, img, low, off);
	mutex_unlock(&v->ctl);
out:
	kfree(s);
	return r ? r : count;
}

static DEVICE_ATTR(backing_file, 0444, vd_show_backing, NULL);
static DEVICE_ATTR(offset, 0444, vd_show_zero, NULL);
static DEVICE_ATTR(sizelimit, 0444, vd_show_zero, NULL);
static DEVICE_ATTR(autoclear, 0444, vd_show_zero, NULL);
static DEVICE_ATTR(partscan, 0444, vd_show_zero, NULL);
static DEVICE_ATTR(dio, 0444, vd_show_dio, NULL);
static DEVICE_ATTR(vd_mode, 0444, vd_show_mode, NULL);
static DEVICE_ATTR(vd_extents, 0444, vd_show_extents, NULL);
static DEVICE_ATTR(vd_attach, 0200, NULL, vd_store_attach);
static DEVICE_ATTR(vd_debug, 0444, vd_show_debug, NULL);

static struct attribute *vd_attrs[] = {
	&dev_attr_backing_file.attr,
	&dev_attr_offset.attr,
	&dev_attr_sizelimit.attr,
	&dev_attr_autoclear.attr,
	&dev_attr_partscan.attr,
	&dev_attr_dio.attr,
	&dev_attr_vd_mode.attr,
	&dev_attr_vd_extents.attr,
	&dev_attr_vd_attach.attr,
	&dev_attr_vd_debug.attr,
	NULL,
};

static struct attribute_group vd_group = {
	.name = "loop",
	.attrs = vd_attrs,
};

/* ---------------------------------------------------------------- module */

static void vd_free_one(struct vdl *v)
{
	if (v->disk) {
		if (v->disk->flags & GENHD_FL_UP) {
			sysfs_remove_group(&disk_to_dev(v->disk)->kobj, &vd_group);
			del_gendisk(v->disk);
		}
		put_disk(v->disk);
	}
	if (v->q)
		blk_cleanup_queue(v->q);
	if (v->worker)
		kthread_stop(v->worker);
}

static int __init vd_init(void)
{
	int i, r = -ENOMEM;

	if (max_devs < 1 || max_devs > 8)
		max_devs = 2;
	vd_io_pool = mempool_create_kmalloc_pool(32, sizeof(struct vd_io));
	if (!vd_io_pool)
		return -ENOMEM;
	vd_bs = bioset_create(16, 0);
	if (!vd_bs)
		goto e_pool;
	vd_major = register_blkdev(0, VD_NAME);
	if (vd_major <= 0) {
		r = vd_major ? vd_major : -EBUSY;
		goto e_bs;
	}
	vdls = kcalloc(max_devs, sizeof(*vdls), GFP_KERNEL);
	if (!vdls)
		goto e_blk;
	for (i = 0; i < max_devs; i++) {
		struct vdl *v = &vdls[i];
		v->idx = i;
		mutex_init(&v->ctl);
		init_waitqueue_head(&v->drain);
		spin_lock_init(&v->slow_lock);
		bio_list_init(&v->slow);
#ifdef VD_DEBUG
		spin_lock_init(&v->dbg_lock);
		INIT_LIST_HEAD(&v->out);
#endif
		atomic_set(&v->inflight, 0);
		v->worker = kthread_run(vd_worker, v, "vdloop%d", i);
		if (IS_ERR(v->worker)) {
			r = PTR_ERR(v->worker);
			v->worker = NULL;
			goto e_devs;
		}
		v->q = blk_alloc_queue(GFP_KERNEL);
		if (!v->q)
			goto e_devs;
		blk_queue_make_request(v->q, vd_make_request);
		blk_queue_merge_bvec(v->q, vd_merge_bvec);
		blk_queue_flush(v->q, REQ_FLUSH | REQ_FUA);
		v->q->queuedata = v;
		v->disk = alloc_disk(1);
		if (!v->disk)
			goto e_devs;
		v->disk->major = vd_major;
		v->disk->first_minor = i;
		v->disk->fops = &vd_fops;
		v->disk->private_data = v;
		v->disk->queue = v->q;
		snprintf(v->disk->disk_name, sizeof(v->disk->disk_name), "loopd%d", i);
		set_capacity(v->disk, 0);
		add_disk(v->disk);
		r = sysfs_create_group(&disk_to_dev(v->disk)->kobj, &vd_group);
		if (r)
			goto e_devs;
	}
	printk(KERN_INFO VD_NAME ": %d devices, major %d\n", max_devs, vd_major);
	return 0;
e_devs:
	for (i = 0; i < max_devs; i++)
		vd_free_one(&vdls[i]);
	kfree(vdls);
e_blk:
	unregister_blkdev(vd_major, VD_NAME);
e_bs:
	bioset_free(vd_bs);
e_pool:
	mempool_destroy(vd_io_pool);
	return r;
}

static void __exit vd_exit(void)
{
	int i;
	for (i = 0; i < max_devs; i++) {
		struct vdl *v = &vdls[i];
		mutex_lock(&v->ctl);
		if (v->state == VD_ATTACHED)
			vd_detach(v, NULL);
		mutex_unlock(&v->ctl);
		vd_free_one(v);
	}
	kfree(vdls);
	unregister_blkdev(vd_major, VD_NAME);
	bioset_free(vd_bs);
	mempool_destroy(vd_io_pool);
}

module_init(vd_init);
module_exit(vd_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("loop device without duplicate page cache (bmap remap) for old Kindle kernels");
