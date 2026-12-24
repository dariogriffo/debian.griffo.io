REPO=topgrade-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=topgrade
ARCHITECTURES="amd64,arm64,armhf"

find deb/ -mindepth 2 -type f -name "${PACKAGE_NAME}_*" -delete

# Upstream's .deb binaries need glibc 2.39 on every arch: no bookworm, no jammy.
export EXCLUDE="bookworm:amd64 bookworm:arm64 bookworm:armhf jammy:amd64 jammy:arm64 jammy:armhf"
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
