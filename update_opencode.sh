REPO=opencode-debian
PACKAGE_VERSION=$1
BUILD_VERSION=${2:-1}
PACKAGE_NAME=opencode
ARCHITECTURES="amd64,arm64"

# One release builds two packages: opencode (the desktop app, upstream's own
# package name) and opencode-cli (the terminal agent). Narrow patterns:
# "opencode" is a prefix of "opencode-cli".
find deb/ -mindepth 2 -type f \( -name "opencode_*" -o -name "opencode-cli_*" \) -delete

./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} opencode ${ARCHITECTURES}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} opencode ${ARCHITECTURES}
./download_deb_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} opencode-cli ${ARCHITECTURES}
./download_ubuntu_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} opencode-cli ${ARCHITECTURES}

cd ${PWD}

find src/ -type f -name "${PACKAGE_NAME}_*" -delete 2>/dev/null || true
./download_src_file.sh ${REPO} ${PACKAGE_VERSION} ${BUILD_VERSION} ${PACKAGE_NAME}
