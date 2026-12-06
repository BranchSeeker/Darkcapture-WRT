#!/bin/sh
# Darkcapture-WRT installer for OpenWrt 25+.
#
# Permanent link (always the newest installer):
#   https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/install.sh
#
# Mirror from the repository branch:
#   https://raw.githubusercontent.com/BranchSeeker/Darkcapture-WRT/main/install.sh
#
# During installation a copy is stored on the router:
#   /usr/libexec/darkcapture-wrt/install.sh
#
# Usage:
#   sh install.sh [options]
#   sh install.sh --uninstall
#
# The installer downloads the APK packages of the newest GitHub release and
# installs them with apk, so the router keeps a normal package installation
# (`apk del mrdark-core` works, /etc/config/mrdark survives upgrades).
# If the APK path is unavailable -- no release yet, download failure, missing
# dependencies or --no-deps -- it falls back to the source tarball of the same
# release and copies the files into place.
# Wi-Fi drivers are intentionally NOT installed.

set -u

REPO="BranchSeeker/Darkcapture-WRT"
BRANCH="main"
RAW_BASE="https://raw.githubusercontent.com/$REPO/$BRANCH"
GH_BASE="https://github.com/$REPO"
API_LATEST="https://api.github.com/repos/$REPO/releases/latest"
INSTALLER_DIR="/usr/libexec/darkcapture-wrt"
INSTALLER_PATH="$INSTALLER_DIR/install.sh"
VERSION_FILE="/etc/darkcapture-wrt.version"
UA="Darkcapture-WRT-installer"

# github.com is blocked by some ISPs (in RU 443 to github.com times out while
# raw.githubusercontent.com and public proxies keep working). Every github.com
# URL is therefore tried directly first and then through these prefixes; a
# proxy URL is simply the prefix followed by the original URL, e.g.
#   https://gh-proxy.com/https://github.com/<repo>/releases/latest/download/...
# Override with GH_MIRRORS="https://my.mirror/" or GH_MIRRORS="" to disable.
GH_MIRRORS=${GH_MIRRORS:-"https://gh-proxy.com/ https://ghfast.top/ https://ghproxy.net/"}

# Package and asset names are part of the release contract: the workflow
# uploads both the pinned (mrdark-core-1.0.0-r57.apk) and the stable
# (mrdark-core.apk) names, and the stable ones are what we download here.
CORE_PKG="mrdark-core"
LUCI_PKG="luci-app-mrdark"
CORE_APK="mrdark-core.apk"
LUCI_APK="luci-app-mrdark.apk"

VERSION=""
NO_DEPS=0
NO_LUCI=0
WITH_HCX=0
UNINSTALL=0
FORCE=0
RELEASE_TAG=""
RELEASE_TAR=""
ASSET_BASE=""
MODE=""
TMP=""
src_root=""
pkg=""

say() { printf '%s\n' "$*"; }
ok() { printf '[+] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die() { printf '[-] %s\n' "$*" >&2; exit 1; }

cleanup() {
	if [ -n "${TMP:-}" ] && [ -d "$TMP" ]; then
		rm -rf "$TMP"
	fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' HUP INT TERM

usage() {
	cat <<EOF
Установщик Darkcapture-WRT (OpenWrt 25+)

Использование:
  sh install.sh [опции]

Опции:
  --version TAG     установить конкретный релиз (или "main")
  --no-luci         только ядро и CLI, без LuCI
  --with-hcxtools   дополнительно установить hcxtools (.22000)
  --no-deps         не устанавливать пакеты OpenWrt (копирование файлов)
  --uninstall       удалить Darkcapture-WRT (конфиг и артефакты сохраняются)
  --force           продолжить на неподдерживаемой версии OpenWrt
  -h, --help        показать эту справку

Установщик скачивает APK последнего релиза и ставит их через apk, поэтому
обновление и удаление работают как у обычного пакета OpenWrt. Обязательные
зависимости (aircrack-ng, tcpdump, iw, ucode, ...) доустанавливаются из фидов.
Драйверы Wi-Fi НЕ устанавливаются: нужен адаптер, уже поддерживаемый
вашей сборкой OpenWrt. Драйверы для TP-Link не требуются.

Сам установщик всегда доступен по постоянной ссылке:
  $GH_BASE/releases/latest/download/install.sh
EOF
}

parse_args() {
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--version)
				[ "$#" -ge 2 ] || die "для --version нужен тег"
				VERSION=$2
				shift 2
				;;
			--version=*)
				VERSION=${1#*=}
				[ -n "$VERSION" ] || die "для --version нужен тег"
				shift
				;;
			--no-luci)
				NO_LUCI=1
				shift
				;;
			--with-hcxtools)
				WITH_HCX=1
				shift
				;;
			--no-deps)
				NO_DEPS=1
				shift
				;;
			--uninstall)
				UNINSTALL=1
				shift
				;;
			--force)
				FORCE=1
				shift
				;;
			-h|--help)
				usage
				exit 0
				;;
			*)
				die "неизвестная опция: $1 (см. --help)"
				;;
		esac
	done
}

require_root() {
	[ "$(id -u 2>/dev/null)" = "0" ] || die "запустите от root (ssh root@router)"
}

check_openwrt() {
	_rel=""
	if [ -r /etc/openwrt_release ]; then
		. /etc/openwrt_release
		_rel=${DISTRIB_RELEASE:-}
	fi

	_major=""
	case "$_rel" in
		[0-9]*)
			_major=${_rel%%.*}
			case "$_major" in
				*[!0-9]*) _major="" ;;
			esac
			;;
	esac

	if [ -n "$_major" ] && [ "$_major" -lt 25 ]; then
		if [ "$FORCE" = "1" ]; then
			warn "OpenWrt $_rel старше 25; продолжаю из-за --force"
		else
			die "требуется OpenWrt 25+ (найдено: ${_rel:-неизвестно}); используйте --force, чтобы продолжить"
		fi
	elif [ -z "$_rel" ]; then
		warn "не удалось прочитать /etc/openwrt_release; проверяю apk"
	fi

	command -v apk >/dev/null 2>&1 ||
		die "apk не найден: установщику нужен OpenWrt 25+ (apk-tools)"
}

fetch() {
	_url=$1
	_out=$2
	rm -f "$_out"

	if command -v uclient-fetch >/dev/null 2>&1; then
		uclient-fetch -q -T 60 -U "$UA" -O "$_out" "$_url" 2>/dev/null
	elif command -v wget >/dev/null 2>&1; then
		wget -q -T 60 -U "$UA" -O "$_out" "$_url" 2>/dev/null
	elif command -v curl >/dev/null 2>&1; then
		curl -fsSL -A "$UA" --connect-timeout 20 --max-time 180 -o "$_out" "$_url" 2>/dev/null
	else
		warn "не найден загрузчик (uclient-fetch, wget или curl)"
		return 1
	fi

	_rc=$?
	[ "$_rc" -eq 0 ] || return "$_rc"
	[ -s "$_out" ] || return 1
	return 0
}

# fetch a github.com URL, falling back to public proxies when the direct
# attempt fails (blocked TCP 443, DNS poisoning, captive portal, ...)
fetch_gh() {
	_url=$1
	_out=$2

	if fetch "$_url" "$_out"; then
		return 0
	fi

	case "$_url" in
		https://github.com/*) ;;
		*) return 1 ;;
	esac
	[ -n "$GH_MIRRORS" ] || return 1

	for _m in $GH_MIRRORS; do
		warn "github.com недоступен, пробую зеркало $_m"
		if fetch "$_m$_url" "$_out"; then
			ok "скачано через $_m"
			return 0
		fi
	done
	return 1
}

install_deps() {
	if [ "$NO_DEPS" = "1" ]; then
		warn "пропускаю установку зависимостей (--no-deps)"
		return 0
	fi

	say "[*] Обновляю индексы apk..."
	apk update || die "apk update завершился ошибкой; проверьте сеть и /etc/apk/repositories"

	_deps="aircrack-ng tcpdump iw uci ucode ucode-mod-fs"
	say "[*] Устанавливаю зависимости: $_deps"
	# Word splitting is intentional: apk takes a list of packages.
	# shellcheck disable=SC2086
	apk add $_deps || die "не удалось установить зависимости ядра"

	# Needed for HTTPS downloads; most images already ship it.
	if ! apk add ca-bundle >/dev/null 2>&1; then
		warn "ca-bundle недоступен; HTTPS-загрузка может не работать"
	fi

	if [ "$NO_LUCI" = "0" ]; then
		_ui="luci-base rpcd rpcd-mod-ucode rpcd-mod-file ucode-mod-uci ucode-mod-ubus"
		say "[*] Устанавливаю зависимости LuCI: $_ui"
		# shellcheck disable=SC2086
		apk add $_ui || die "не удалось установить зависимости LuCI (для headless используйте --no-luci)"
	fi

	if [ "$WITH_HCX" = "1" ]; then
		if apk add hcxtools >/dev/null 2>&1; then
			ok "hcxtools установлен"
		else
			warn "hcxtools нет в фидах; вывод .22000 будет отключён"
		fi
	fi
}

resolve_release() {
	if [ -n "$VERSION" ]; then
		case "$VERSION" in
			main|master)
				RELEASE_TAG=$VERSION
				ASSET_BASE=""
				RELEASE_TAR="$GH_BASE/archive/refs/heads/$VERSION.tar.gz"
				ok "источник: ветка $VERSION"
				return 0
				;;
			*)
				RELEASE_TAG=$VERSION
				ASSET_BASE="$GH_BASE/releases/download/$VERSION"
				RELEASE_TAR="$GH_BASE/archive/refs/tags/$VERSION.tar.gz"
				ok "релиз: $RELEASE_TAG"
				return 0
				;;
		esac
	fi

	# GitHub's "latest" download path always points at the newest release, so
	# the asset URLs below need no API call at all.
	ASSET_BASE="$GH_BASE/releases/latest/download"
	say "[*] Ищу последний релиз..."

	_ver="$TMP/VERSION"
	if fetch_gh "$ASSET_BASE/VERSION" "$_ver"; then
		RELEASE_TAG=$(sed -n '1s/[[:space:]]*$//;1p' "$_ver")
	fi
	if [ -z "$RELEASE_TAG" ]; then
		_json="$TMP/release.json"
		if fetch_gh "$API_LATEST" "$_json"; then
			RELEASE_TAG=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_json" | head -n1)
		fi
	fi

	if [ -n "$RELEASE_TAG" ]; then
		RELEASE_TAR="$GH_BASE/archive/refs/tags/$RELEASE_TAG.tar.gz"
		ok "последний релиз: $RELEASE_TAG"
	else
		RELEASE_TAG="latest"
		RELEASE_TAR="$GH_BASE/archive/refs/heads/$BRANCH.tar.gz"
		warn "не удалось определить последний релиз; резервный источник — ветка $BRANCH"
	fi

	# Keep the released installer on the router, not the copy we were run from.
	if fetch_gh "$ASSET_BASE/install.sh" "$TMP/install.sh"; then
		:
	else
		rm -f "$TMP/install.sh"
	fi
}

install_apks() {
	if [ "$NO_DEPS" = "1" ]; then
		say "[*] --no-deps: ставлю файлы без пакетного менеджера"
		return 1
	fi
	if [ -z "$ASSET_BASE" ]; then
		say "[*] Ставлю из исходников ветки $BRANCH"
		return 1
	fi

	_core="$TMP/$CORE_APK"
	_luci="$TMP/$LUCI_APK"

	say "[*] Скачиваю пакеты релиза $RELEASE_TAG..."
	if ! fetch_gh "$ASSET_BASE/$CORE_APK" "$_core"; then
		warn "не удалось скачать $CORE_APK"
		return 1
	fi

	_set="$_core"
	if [ "$NO_LUCI" = "0" ]; then
		if fetch_gh "$ASSET_BASE/$LUCI_APK" "$_luci"; then
			_set="$_core $_luci"
		else
			warn "не удалось скачать $LUCI_APK; ставлю только ядро"
		fi
	fi

	# The release packages are unsigned, so apk wants --allow-untrusted.
	# Word splitting is intentional: apk takes a list of files.
	# shellcheck disable=SC2086
	if apk add --allow-untrusted $_set; then
		MODE="apk"
		return 0
	fi
	# Older/newer apk builds may spell the switch differently.
	# shellcheck disable=SC2086
	if apk add $_set; then
		MODE="apk"
		return 0
	fi

	warn "apk не смог установить пакеты релиза; ставлю из исходников"
	return 1
}

download_and_extract() {
	_tar="$TMP/release.tar.gz"
	say "[*] Скачиваю $RELEASE_TAG..."
	if ! fetch_gh "$RELEASE_TAR" "$_tar"; then
		die "не удалось скачать $RELEASE_TAG; проверьте DNS/TLS/ca-bundle (зеркала: $GH_MIRRORS)"
	fi

	tar -tzf "$_tar" >/dev/null 2>&1 || die "скачанный архив не является корректным tar.gz"
	mkdir -p "$TMP/src" || die "не удалось создать $TMP/src"
	tar -xzf "$_tar" -C "$TMP/src" || die "не удалось распаковать архив"

	for _d in "$TMP/src"/*; do
		[ -d "$_d" ] || continue
		src_root=$_d
		break
	done
	[ -n "$src_root" ] || die "в архиве нет каталога верхнего уровня"

	pkg="$src_root/packages"
	[ -d "$pkg/mrdark-core/files" ] || die "в релизе нет packages/mrdark-core"
	if [ "$NO_LUCI" = "0" ]; then
		[ -d "$pkg/luci-app-mrdark/root" ] || die "в релизе нет packages/luci-app-mrdark"
	fi
}

install_core() {
	say "[*] Устанавливаю ядро..."

	if [ -x /etc/init.d/mrdark ]; then
		/etc/init.d/mrdark stop >/dev/null 2>&1 || true
	fi
	if [ -x /usr/libexec/mrdark/cleanup.sh ]; then
		/usr/libexec/mrdark/cleanup.sh >/dev/null 2>&1 || true
	fi

	mkdir -p /etc/config /etc/init.d /etc/uci-defaults /usr/bin || die "не удалось создать каталоги ядра"
	rm -rf /usr/libexec/mrdark || die "не удалось удалить /usr/libexec/mrdark"
	mkdir -p /usr/libexec/mrdark || die "не удалось создать /usr/libexec/mrdark"
	cp -R "$pkg/mrdark-core/files/usr/libexec/mrdark/." /usr/libexec/mrdark/ ||
		die "не удалось скопировать скрипты ядра"
	chmod 0755 /usr/libexec/mrdark/* || die "не удалось выставить права на скрипты ядра"

	cp "$pkg/mrdark-core/files/usr/bin/mrdark" /usr/bin/mrdark ||
		die "не удалось установить CLI mrdark"
	chmod 0755 /usr/bin/mrdark

	cp "$pkg/mrdark-core/files/etc/init.d/mrdark" /etc/init.d/mrdark ||
		die "не удалось установить init-скрипт"
	chmod 0755 /etc/init.d/mrdark

	cp "$pkg/mrdark-core/files/etc/uci-defaults/90_mrdark" /etc/uci-defaults/90_mrdark ||
		die "не удалось установить uci-defaults"
	chmod 0755 /etc/uci-defaults/90_mrdark

	if [ -f /etc/config/mrdark ]; then
		say "[*] Сохраняю существующий /etc/config/mrdark"
	else
		cp "$pkg/mrdark-core/files/etc/config/mrdark" /etc/config/mrdark ||
			die "не удалось установить /etc/config/mrdark"
		chmod 0600 /etc/config/mrdark
	fi
}

install_luci() {
	if [ "$NO_LUCI" = "1" ]; then
		say "[*] Пропускаю LuCI (--no-luci)"
		return 0
	fi

	say "[*] Устанавливаю LuCI-приложение..."
	mkdir -p /www/luci-static/resources/view /usr/share/luci/menu.d \
		/usr/share/rpcd/acl.d /usr/share/rpcd/ucode ||
		die "не удалось создать каталоги LuCI"

	cp "$pkg/luci-app-mrdark/htdocs/luci-static/resources/view/mrdark.js" \
		/www/luci-static/resources/view/mrdark.js ||
		die "не удалось установить LuCI-вью"
	cp "$pkg/luci-app-mrdark/root/usr/share/luci/menu.d/luci-app-mrdark.json" \
		/usr/share/luci/menu.d/luci-app-mrdark.json ||
		die "не удалось установить меню LuCI"
	cp "$pkg/luci-app-mrdark/root/usr/share/rpcd/acl.d/luci-app-mrdark.json" \
		/usr/share/rpcd/acl.d/luci-app-mrdark.json ||
		die "не удалось установить ACL rpcd"
	cp "$pkg/luci-app-mrdark/root/usr/share/rpcd/ucode/mrdark.uc" \
		/usr/share/rpcd/ucode/mrdark.uc ||
		die "не удалось установить rpcd-плагин"

	chmod 0644 /www/luci-static/resources/view/mrdark.js \
		/usr/share/luci/menu.d/luci-app-mrdark.json \
		/usr/share/rpcd/acl.d/luci-app-mrdark.json \
		/usr/share/rpcd/ucode/mrdark.uc ||
		die "не удалось выставить права на файлы LuCI"
}

install_self() {
	mkdir -p "$INSTALLER_DIR" || die "не удалось создать $INSTALLER_DIR"

	if [ -f "$TMP/install.sh" ]; then
		cp "$TMP/install.sh" "$INSTALLER_PATH" || warn "не удалось сохранить установщик"
	elif [ -n "$src_root" ] && [ -f "$src_root/install.sh" ]; then
		cp "$src_root/install.sh" "$INSTALLER_PATH" || warn "не удалось сохранить установщик"
	elif [ -f "$0" ] && [ "$(basename "$0")" != "sh" ]; then
		cp "$0" "$INSTALLER_PATH" || warn "не удалось сохранить установщик"
	else
		warn "install.sh не найден; $INSTALLER_PATH отсутствует"
	fi

	if [ -f "$INSTALLER_PATH" ]; then
		chmod 0755 "$INSTALLER_PATH"
	fi
	printf '%s\n' "$RELEASE_TAG" >"$VERSION_FILE" 2>/dev/null ||
		warn "не удалось записать $VERSION_FILE"
}

apply_defaults() {
	say "[*] Применяю настройки и запускаю службу..."

	if [ -x /etc/uci-defaults/90_mrdark ]; then
		/etc/uci-defaults/90_mrdark >/dev/null 2>&1 ||
			warn "uci-defaults завершился ошибкой; проверьте /etc/config/mrdark"
	fi

	/etc/init.d/mrdark enable >/dev/null 2>&1 || warn "не удалось включить службу mrdark"
	/etc/init.d/mrdark restart >/dev/null 2>&1 || warn "служба mrdark не перезапустилась"

	if [ -x /etc/init.d/rpcd ]; then
		/etc/init.d/rpcd restart >/dev/null 2>&1 || warn "не удалось перезапустить rpcd"
	fi

	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache 2>/dev/null
}

iw_monitor_check() {
	_out="$TMP/iw-phy.txt"
	iw phy >"$_out" 2>/dev/null &
	_pid=$!
	_i=0
	while [ "$_i" -lt 5 ] && kill -0 "$_pid" 2>/dev/null; do
		sleep 1
		_i=$((_i + 1))
	done
	if kill -0 "$_pid" 2>/dev/null; then
		kill -9 "$_pid" 2>/dev/null
		# do not wait: a process stuck in D state would never be reaped
		return 124
	fi
	wait "$_pid" 2>/dev/null
	grep -q '\* monitor' "$_out" 2>/dev/null
}

post_checks() {
	say ""
	ok "Darkcapture-WRT $RELEASE_TAG установлен"
	say "  Версия:     $RELEASE_TAG"
	if [ "$MODE" = "apk" ]; then
		say "  Режим:      apk (пакеты $CORE_PKG, $LUCI_PKG)"
	else
		say "  Режим:      копирование файлов"
	fi
	say "  CLI:        mrdark"
	if [ "$NO_LUCI" = "0" ]; then
		say "  LuCI:       Services -> Darkcapture-WRT"
	fi
	say "  Артефакты:  /root/cap"
	say "  Установщик: $INSTALLER_PATH"

	for _cmd in aireplay-ng tcpdump iw ucode; do
		command -v "$_cmd" >/dev/null 2>&1 || warn "не найдена команда: $_cmd"
	done

	if command -v iw >/dev/null 2>&1; then
		iw_monitor_check
		case $? in
			0) ok "monitor mode поддерживается хотя бы одним радио" ;;
			124) warn "iw phy не ответил за 5 с; проверьте адаптер вручную" ;;
			*) warn "monitor mode не найден: используйте адаптер, поддерживаемый вашей сборкой OpenWrt" ;;
		esac
	else
		warn "iw не найден; не могу проверить monitor mode"
	fi

	if ! command -v hcxpcapngtool >/dev/null 2>&1; then
		say "  Совет: 'apk add hcxtools' (или --with-hcxtools) включает вывод .22000"
	fi

	if command -v pgrep >/dev/null 2>&1; then
		if pgrep -f 'mrdark/worker.sh' >/dev/null 2>&1; then
			ok "воркер mrdark запущен"
		else
			warn "воркер mrdark не запущен; проверьте 'logread | grep mrdark'"
		fi
	fi
}

do_uninstall() {
	say "[*] Удаляю Darkcapture-WRT..."

	if [ -x /etc/init.d/mrdark ]; then
		/etc/init.d/mrdark stop >/dev/null 2>&1 || true
		/etc/init.d/mrdark disable >/dev/null 2>&1 || true
	fi
	if [ -x /usr/libexec/mrdark/cleanup.sh ]; then
		/usr/libexec/mrdark/cleanup.sh >/dev/null 2>&1 || true
	fi

	# The config must survive: keep a copy in case apk removes it.
	if [ -f /etc/config/mrdark ]; then
		cp /etc/config/mrdark "$TMP/mrdark.conf.bak" 2>/dev/null || true
	fi

	# Packages installed through apk go away cleanly; file-mode installs and
	# older versions are handled by the explicit removals below.
	apk del "$CORE_PKG" "$LUCI_PKG" >/dev/null 2>&1 || true

	if [ ! -f /etc/config/mrdark ] && [ -f "$TMP/mrdark.conf.bak" ]; then
		cp "$TMP/mrdark.conf.bak" /etc/config/mrdark 2>/dev/null &&
			chmod 0600 /etc/config/mrdark 2>/dev/null
	fi

	rm -f /etc/rc.d/S95mrdark /etc/rc.d/K10mrdark
	rm -rf /usr/libexec/mrdark
	rm -f /usr/bin/mrdark /etc/init.d/mrdark /etc/uci-defaults/90_mrdark
	rm -f /www/luci-static/resources/view/mrdark.js
	rm -f /usr/share/luci/menu.d/luci-app-mrdark.json
	rm -f /usr/share/rpcd/acl.d/luci-app-mrdark.json
	rm -f /usr/share/rpcd/ucode/mrdark.uc
	rm -f /etc/darkcapture-wrt.version
	rm -rf /tmp/mrdark
	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache 2>/dev/null

	if [ -x /etc/init.d/rpcd ]; then
		/etc/init.d/rpcd restart >/dev/null 2>&1 || true
	fi

	ok "Darkcapture-WRT удалён"
	say "  Сохранено: /etc/config/mrdark, /root/cap"
	say "  Установщик сохранён: $INSTALLER_PATH"
	say "  Полное удаление: rm -rf $INSTALLER_DIR"
}

main() {
	parse_args "$@"
	require_root

	TMP=$(mktemp -d /tmp/darkcapture.XXXXXX) || die "не удалось создать временный каталог"

	if [ "$UNINSTALL" = "1" ]; then
		do_uninstall
		exit 0
	fi

	check_openwrt
	install_deps
	resolve_release

	if install_apks; then
		ok "пакеты установлены через apk"
	else
		say "[*] Устанавливаю из исходников..."
		download_and_extract
		install_core
		install_luci
	fi

	install_self
	apply_defaults
	post_checks
}

main "$@"
