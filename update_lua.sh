REPO=lua-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=lua5.5
# Debian's split of source lua5.5: lua5.5, liblua5.5-0, liblua5.5-dev. Only the
# latest Lua minor is shipped. On forky, sid and stonking the archive's own
# lua5.5 of the same Lua release sorts above <ver>-<build>~griffo and wins.

for p in lua5.5 liblua5.5-0 liblua5.5-dev; do
  find deb/ -mindepth 2 -type f -name "${p}_*" -delete
done

# The architectures Debian builds lua5.5 for. bookworm has no riscv64 or
# loong64 port; no Ubuntu i386 or loong64, as for the other packages here.
export EXCLUDE="bookworm:riscv64 bookworm:loong64"
for p in lua5.5 liblua5.5-0 liblua5.5-dev; do
  ./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${p} amd64,arm64,armhf,i386,loong64,ppc64el,riscv64,s390x
  ./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${p} amd64,arm64,armhf,ppc64el,riscv64,s390x
done

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
