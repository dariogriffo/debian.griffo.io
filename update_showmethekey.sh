REPO=showmethekey-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=showmethekey
ARCHITECTURES="amd64,arm64"

find deb/ -mindepth 2 -type f -name "*${PACKAGE_NAME}*" -delete

# Show Me The Key needs libadwaita 1.4+ (AdwToolbarView); bookworm ships 1.2 and
# jammy 1.1, so neither arch is published there. Every other suite takes both.
export EXCLUDE="bookworm:amd64 bookworm:arm64 jammy:amd64 jammy:arm64"
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME} ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "*${PACKAGE_NAME}*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
