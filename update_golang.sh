REPO=golang-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=golang
# Debian's split: golang-defaults (golang, golang-go, golang-any, golang-src,
# golang-doc) plus one golang-1.NN toolchain source. Only the latest minor is
# kept: staged files of other minors are dropped here, and generate_index.sh
# (RETIRE_SERIES) removes the old golang-1.NN source from each suite.
MINOR=$(echo "$PACKAGE_VERSION" | cut -d. -f1,2)

find deb/ src/ -mindepth 2 \( -type f -o -type l \) -name 'golang-1.[0-9]*' ! -name "golang-${MINOR}[_-]*" -delete
for p in golang-go golang golang-any golang-src golang-doc golang-${MINOR} golang-${MINOR}-go golang-${MINOR}-src golang-${MINOR}-doc; do
  find deb/ -mindepth 2 \( -type f -o -type l \) -name "${p}_*" -delete
done

export EXCLUDE="bookworm:riscv64 bookworm:loong64"
for p in golang-go golang golang-any golang-${MINOR}-go; do
  ./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${p} amd64,arm64,armhf,i386,loong64,ppc64el,riscv64,s390x
  ./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${p} amd64,arm64,armhf,ppc64el,riscv64,s390x
done
for p in golang-src golang-doc golang-${MINOR} golang-${MINOR}-src golang-${MINOR}-doc; do
  ./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${p} all
  ./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${p} all
done

find src/ -mindepth 1 \( -type f -o -type l \) \( -name "golang-defaults_*" -o -name "golang-${MINOR}_*" \) -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} golang-${MINOR}
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} golang-defaults
