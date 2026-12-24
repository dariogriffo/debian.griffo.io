REPO=golangci-lint-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=golangci-lint

find deb/ -mindepth 2 -type f -name "${PACKAGE_NAME}_*" -delete

# Every Linux arch upstream builds that the mirror carries. bookworm has no
# riscv64 or loong64 port; no Ubuntu i386, armel or loong64, as for the other
# packages here.
ARCHITECTURES="amd64,arm64,armel,armhf,i386,loong64,ppc64el,riscv64,s390x"
export EXCLUDE="bookworm:riscv64 bookworm:loong64"
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

ARCHITECTURES="amd64,arm64,armhf,ppc64el,riscv64,s390x"
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
