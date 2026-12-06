# Darkcapture-WRT

Превращает ваш обычный OpenWrt-роутер в **DarkcaptureWRT** — автономную станцию
захвата EAPOL-рукопожатий: скан эфира, выбор цели, deauth, захват, проверка
пригодности хэша и сохранение артефактов (cap файлов). Управление — из LuCI или по SSH.

> Только для лабораторных работ и сетей, на которые у вас есть разрешение.

## Системные требования

| | |
|---|---|
| ОС | **OpenWrt 25+** (apk; проверено на 25.12) |
| Постоянная память | **~8 МБ** под сам Darkcapture-WRT; зависимости (aircrack-ng, LuCI и др.) |
| Wi-Fi | Желательно **два диапазона**: **2.4 ГГц** — захват (Capture), **5 ГГц** — удалённое подключение и просмотр состояния |
| Адаптер | Должен поддерживать **monitor mode** и инъекцию. |
| Доступ | SSH root (или LuCI) |

На одном радио 2.4 ГГц во время захвата интерфейс уходит в monitor mode, поэтому
SSH/LuCI по этому же диапазону может пропасть. Для управления лучше использовать
5 ГГц, Ethernet или второе радио. Если на 2.4 ГГц уже поднята точка доступа,
радио нужно освободить — иначе воркер вернёт `E_RADIO_BUSY`.

Проверено на **Zbtlink ZBT-WE826** (ramips/mt7620, встроенное радио rt2800soc) и
на x86-виртуалке с USB-адаптером. История изменений — [CHANGELOG.md](CHANGELOG.md).

## Установка через SSH — одной командой

```sh
uclient-fetch -O /tmp/darkcapture-install.sh https://raw.githubusercontent.com/BranchSeeker/Darkcapture-WRT/main/install.sh && sh /tmp/darkcapture-install.sh
```

`uclient-fetch` есть в любом OpenWrt; `wget` там может отсутствовать (в busybox
его часто нет). `raw.githubusercontent.com` работает и в сетях, где сам
`github.com` заблокирован — установщик дальше сам берёт пакеты последнего
релиза, при необходимости через зеркала.

Если и `raw.githubusercontent.com` недоступен, те же файлы отдаёт jsDelivr:

```sh
uclient-fetch -O /tmp/darkcapture-install.sh https://cdn.jsdelivr.net/gh/BranchSeeker/Darkcapture-WRT@main/install.sh && sh /tmp/darkcapture-install.sh
```

## Зеркала

`github.com` блокируется частью провайдеров (в РФ 443 к github.com часто
таймаутится, при этом `raw.githubusercontent.com` и публичные прокси работают).
Установщик пробует адрес напрямую, а затем через прокси по очереди:

```text
https://gh-proxy.com/     https://ghfast.top/     https://ghproxy.net/
```

Прокси-ссылка — это просто префикс плюс исходный адрес:

```sh
uclient-fetch -O /tmp/dc.sh https://gh-proxy.com/https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/install.sh
sh /tmp/dc.sh
```

Свой список зеркал задаётся переменной (пустое значение отключает их):

```sh
GH_MIRRORS="https://my.mirror/" sh /usr/libexec/darkcapture-wrt/install.sh
```

Если до GitHub не доходит вообще ничего, скачайте оба APK на компьютере и
загрузите их на роутер:

```sh
# на роутере: принять файлы с ПК
scp mrdark-core.apk luci-app-mrdark.apk root@192.168.1.1:/tmp/
# и установить
apk add --allow-untrusted /tmp/mrdark-core.apk /tmp/luci-app-mrdark.apk
```

Или через LuCI: **System → Software → Upload Package**.

Установщик всегда доступен по постоянной ссылке — она указывает на последний релиз:

```text
https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/install.sh
```

Дубликат в ветке (на случай, если релизов ещё нет):

```text
https://raw.githubusercontent.com/BranchSeeker/Darkcapture-WRT/main/install.sh
```

После установки его копия остаётся на роутере:

```text
/usr/libexec/darkcapture-wrt/install.sh
```

## Что делает установщик

Установка идёт через APK: установщик скачивает `mrdark-core.apk` и
`luci-app-mrdark.apk` последнего релиза и ставит их через `apk add`, поэтому
пакет виден в `apk info`, обновляется и удаляется как обычный пакет OpenWrt.
Если APK поставить не удалось (нет релиза, нет сети, `--no-deps`), те же файлы
ставятся из архива исходников того же релиза.

1. Проверяет OpenWrt 25+ и наличие `apk`.
2. Ставит зависимости: `aircrack-ng`, `tcpdump`, `iw`, `uci`, `ucode`,
   `ucode-mod-fs`, `ca-bundle`; для LuCI — `luci-base`, `rpcd-mod-ucode`,
   `rpcd-mod-file` и ucode-модули.
3. Скачивает **последний релиз** с GitHub и устанавливает ядро и LuCI-приложение.
   Если релиза ещё нет, ставится ветка `main`.
4. Сохраняет существующий `/etc/config/mrdark`, включает службу `mrdark`,
   перезапускает `rpcd` и сбрасывает кэш LuCI.
5. Проверяет, поддерживает ли адаптер monitor mode. 

Полезные опции:

```sh
sh /usr/libexec/darkcapture-wrt/install.sh --no-luci             # только ядро и CLI
sh /usr/libexec/darkcapture-wrt/install.sh --with-hcxtools       # + hcxtools (.22000)
sh /usr/libexec/darkcapture-wrt/install.sh --version v1.0.0-r57  # конкретный релиз
```

Обновление или повторная установка (всегда последний релиз):

```sh
sh /usr/libexec/darkcapture-wrt/install.sh
```

Удаление (конфиг и артефакты сохраняются):

```sh
sh /usr/libexec/darkcapture-wrt/install.sh --uninstall
```

## Готовые APK и релизы

Workflow [build-apk.yml](.github/workflows/build-apk.yml) запускается на **каждый
пуш в `main`**, собирает оба пакета (`PKGARCH=all`, в APK — `arch:noarch`) и
публикует релиз `v<версия>-r<номер сборки>`, например `v1.0.0-r57`. Номер сборки
растёт с каждым пушем, поэтому новая версия всегда новее предыдущей и
`apk upgrade` видит обновление.

В каждом релизе:

- `mrdark-core-<версия>.apk`, `luci-app-mrdark-<версия>.apk` — с версией в имени;
- `mrdark-core.apk`, `luci-app-mrdark.apk` — те же файлы со стабильными именами;
- `install.sh` — установщик этого релиза;
- `VERSION` — тег релиза;
- `SHA256SUMS`.

Стабильные ссылки — всегда указывают на последний релиз:

```text
https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/install.sh
https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/mrdark-core.apk
https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/luci-app-mrdark.apk
```

Ручная установка на роутер:

```sh
apk update
wget -O /tmp/mrdark-core.apk https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/mrdark-core.apk
wget -O /tmp/luci-app-mrdark.apk https://github.com/BranchSeeker/Darkcapture-WRT/releases/latest/download/luci-app-mrdark.apk
apk add --allow-untrusted /tmp/mrdark-core.apk /tmp/luci-app-mrdark.apk
```

APK в git не хранятся — только в релизах.

## Использование

LuCI: **Services → Darkcapture-WRT** (вкладки «Сканер», «Задача», «Артефакты», «Настройки»).
Для входа в LuCI у root должен быть пароль (`passwd`): с пустым паролем LuCI
сессию не выдаёт.

CLI:

```sh
mrdark scan
mrdark target add 94:A7:B7:49:DE:2E 1 Lab-2G
mrdark target list
mrdark start
mrdark status
mrdark log -n 50
mrdark artifacts
mrdark stop
```

Артефакты: `/root/cap/<ESSID>/<BSSID>_<дата>.cap` (и `.22000`, если установлен
`hcxtools`). Успех определяется валидатором пар M1–M4, а не размером файла.

> Внутри используются исторические имена: пакеты `mrdark-core` и
> `luci-app-mrdark`, служба `mrdark`, CLI `mrdark`. Это не влияет на установку
> и работу Darkcapture-WRT.

## Ограничения

- Захват только 2.4 ГГц.
- Только EAPOL 4-way.
- Без PMKID и WPS. (в планах)
- Нет уведомлений Telegram/email. (в планах)
- Артефакты в `/root/cap` не переживают sysupgrade.
- Нужен адаптер с monitor mode; встроенное радио подходит не всегда.

## Сборка из исходников

Пакеты `mrdark-core` и `luci-app-mrdark` собираются через OpenWrt SDK 25.12.
Подробности — в [packages/README.md](packages/README.md).

## Лицензия

GPL-2.0-only. См. [LICENSE](LICENSE).
