#!/bin/sh
# 在 build host 上编：sh build.sh <装着 VdBatch.java 的目录>，得到 vdbatch.jar（里面只有一个 classes.dex；时间固定，重编逐字节一样）
set -e
D=$(cd "$1" && pwd); A=${AOSP_DIR:-$AOSP_WORK}
docker run --rm --cpus=2 --memory=1g -v "$A:/aosp:ro" -v "$D:/w" vdaosp:7.1 sh -ec '
  cd /w; rm -rf c vdbatch.jar classes.dex; mkdir c
  javac -source 1.7 -target 1.7 -encoding UTF-8 -Xlint:-options -d c VdBatch.java
  LD_LIBRARY_PATH=/aosp/out/host/linux-x86/lib64 /aosp/out/host/linux-x86/bin/dx --dex --output=classes.dex c
  python3 -c "
import zipfile
z=zipfile.ZipFile(\"vdbatch.jar\",\"w\",zipfile.ZIP_DEFLATED); i=zipfile.ZipInfo(\"classes.dex\",(2026,1,1,0,0,0)); i.compress_type=zipfile.ZIP_DEFLATED; i.external_attr=0o644<<16
z.writestr(i,open(\"classes.dex\",\"rb\").read())" 2>/dev/null || python -c "
import zipfile
z=zipfile.ZipFile(\"vdbatch.jar\",\"w\",zipfile.ZIP_DEFLATED); i=zipfile.ZipInfo(\"classes.dex\",(2026,1,1,0,0,0)); i.compress_type=zipfile.ZIP_DEFLATED; i.external_attr=0644<<16
z.writestr(i,open(\"classes.dex\",\"rb\").read())"
  rm -rf c classes.dex; chmod 644 vdbatch.jar'
ls -la "$D/vdbatch.jar"; md5sum "$D/vdbatch.jar"
