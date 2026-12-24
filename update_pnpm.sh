REPO=pnpm-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=pnpm

find deb/ -mindepth 2 -type f -name "${PACKAGE_NAME}_*" -delete

# Every glibc Linux build upstream publishes. bookworm has no riscv64 or
# loong64 port; Ubuntu has no loong64.
ARCHITECTURES="amd64,arm64,riscv64,ppc64el,s390x,loong64"
export EXCLUDE="bookworm:riscv64 bookworm:loong64"
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

ARCHITECTURES="amd64,arm64,riscv64,ppc64el,s390x"
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
