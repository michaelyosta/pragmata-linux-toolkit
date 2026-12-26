# PRAGMATA Linux Toolkit (Launcher Fixes + Native 27-Feature Trainer)

Переносимый набор скриптов и нативный Linux-трейнер для **PRAGMATA** под Linux (Proton + REFramework + Wayland/GTK4).  
Достаточно скачать репозиторий, положить файлы в папку с игрой (или запустить `./install.sh`), один раз выполнить `./setup.sh` — и можно играть.

---

## Какие проблемы запуска на Linux решает этот набор

1. **Краш `steam.exe` (`steamclient_main.c:375` — `Assertion failed: !status`)** при запуске вне контейнера Steam Runtime:
   - Запуск выполняется напрямую через `proton runinprefix` без обёртки `steam.exe` / `lsteamclient`.
2. **Ошибка `RE ENGINE - Aborted: AtomicInt64OnDescriptorHeapResourceSupported`** (часто на NVIDIA GTX 10-й серии и при запуске через `runinprefix`):
   - В режиме `runinprefix` Proton не подставляет переопределения DLL и не копирует `vkd3d-proton` / `DXVK` в свежий префикс, из-за чего Wine грузит встроенный старый `libvkd3d-1.dll`.
   - [run_pragmata.sh](run_pragmata.sh) сам создаёт префикс, копирует актуальные DLL `vkd3d-proton`, `DXVK` и `NVAPI` (для NVIDIA) из вашего Proton и выставляет правильные `WINEDLLOVERRIDES`.
3. **«Телевизионные» цветные полосы (SMPTE) на всех заставках, титульном экране и мониторах внутри игры**:
   - Официальный `Proton - Experimental` от Valve намеренно отключает декодирование H.264 в `libavcodec.so.58` по патентным причинам (`avcodec_find_decoder(H.264) == NULL`), из-за чего вне облачного кэша Steam `winedmo.so` подменяет все видеоролики и внутриигровые экраны в убежище на заглушку `blank.mkv` (цветные полосы).
   - [setup.sh](setup.sh) автоматически устанавливает актуальный **GE-Proton** (`GloriousEggroll/proton-ge-custom` с проверкой SHA512) в `compatibilitytools.d`, а [run_pragmata.sh](run_pragmata.sh) автоматически предпочитает **GE-Proton** с полным нативным декодером H.264/HEVC/AAC (и подтягивает fallback-библиотеки кодеков Steam/SLR, если установлен только официальный Proton).
4. **Зависание зацикленных видеофонов и внутриигровых мониторов на последнем кадре в GE-Proton 11**:
   - В сборках **GE-Proton 11** патч `mfreadwrite` (`0002-mfreadwrite-make-source-reader-video-playback-resili.patch`) при окончании H.264-ролика (`MEEndOfStream`) на `MF_SOURCE_READER_ANY_STREAM` возвращает `stream_index = 0xfffffffe` вместо `0`. Движок RE Engine игнорирует такой индекс, поэтому фон главного меню (`ma1022_Movie`, 6 сек) и зацикленные экраны в убежище замирают на последнем кадре и нагружают поток бесконечным циклом `ReadSample`.
   - Скрипт [`reframework/autorun/pragmata_movie_loop_fix.lua`](reframework/autorun/pragmata_movie_loop_fix.lua) отслеживает активные зацикленные `via.movie.Movie` через `via.movie.MovieManager` и перезапускает их (`reset()`) перед самым последним кадром — видеофоны и экраны крутятся бесконечно без зависания (при необходимости можно переключить в меню `Insert` → `Script Generated UI` → `PRAGMATA Movie Loop Fix`).
5. **Неправильный выбор видеокарты в системах с двумя GPU** (например, GTX 1080 + GTX 1050):
   - Автоматически выбирает дискретную карту с наибольшим объёмом VRAM (или позволяет задать карту вручную через `PRAGMATA_GPU`).
6. **Кириллица и пробелы в пути к игре (`Загрузки` → `Р—Р°РіСЂСѓР·РєРё`)**:
   - REFramework под Wine с русской локалью портит не-ASCII пути и перестаёт видеть скрипты в `reframework/autorun/`.
   - Лаунчер автоматически маппит чистый ASCII-диск `G:` (`pfx/dosdevices/g:`) на папку игры и запускает `G:\PRAGMATA.exe`.
7. **Зависание на логотипе CAPCOM (`REFramework is currently initializing...`)**:
   - Старые сборки `dinput8.dll` (например, встроенные в сторонние Windows-трейнеры) уходят в цикл переподключения D3D12.
   - [setup.sh](setup.sh) автоматически скачивает свежий официальный **REFramework nightly** (`praydog/REFramework-nightly`) и выставляет `REFrameworkConfig_MenuOpen=false`, чтобы оверлей не перехватывал мышь/клавиатуру при старте.
8. **Нерабочие глобальные хоткеи и конфликт фокуса Windows-трейнеров под Wayland**:
   - Вместо внешнего Windows `.exe` под Wine используется **Lua-ядро внутри движка RE Engine** (`reframework/autorun/pragmata_linux_trainer.lua`) + **нативное Linux-окно на GTK4 / Libadwaita** (`pragmata_trainer_gtk.py`), синхронизированные через атомарный JSON IPC. Никаких прав `root` / `ptrace` и конфликтов фокуса с игрой.

---

## Быстрый старт (Quick Start)

### Вариант 1: Положить файлы прямо в папку с игрой (Drop-in)
1. Скачайте архив репозитория (Code → Download ZIP) и распакуйте его содержимое в корневую папку **PRAGMATA** (туда, где лежит `PRAGMATA.exe`).
2. Один раз выполните первичную настройку (установит свежий **GE-Proton** для корректного видео, скачает актуальный `dinput8.dll` от REFramework и проверит зависимости):
   ```bash
   chmod +x setup.sh run_pragmata.sh run_pragmata_with_trainer.sh pragmata_trainer_gtk.py
   ./setup.sh
   ```
3. Запускайте игру вместе с нативным Linux-трейнером:
   ```bash
   ./run_pragmata_with_trainer.sh
   ```
   *(Или только игру со встроенным меню на `Insert`: `./run_pragmata.sh`.)*

### Вариант 2: Установка через `git clone`
```bash
git clone https://github.com/michaelyosta/pragmata-linux-toolkit.git
cd pragmata-linux-toolkit
./install.sh "/путь/к/папке/PRAGMATA"
```
После этого в папке игры появятся все скрипты и установится свежий REFramework — запускайте `./run_pragmata_with_trainer.sh`.

---

## Требования

- **Steam** (нативный, Snap или Flatpak). Рекомендуется **GE-Proton** (устанавливается автоматически через `./setup.sh`), также поддерживается официальный **Proton - Experimental** / Proton 9+.
- `curl`, `unzip`, `tar`, `python3`.
- Для нативного Linux-окна трейнера — **GTK4 + Libadwaita** (если их не ставить, игра и встроенное меню по клавише `Insert` всё равно будут работать):
  - **Ubuntu / Debian:** `sudo apt install python3-gi gir1.2-gtk-4.0 gir1.2-adw-1`
  - **Fedora:** `sudo dnf install python3-gobject gtk4 libadwaita`
  - **Arch / SteamOS:** `sudo pacman -S python-gobject gtk4 libadwaita`

---

## Возможности трейнера (все 27 функций)

Доступны **одновременно** в нативном окне **PRAGMATA Linux Trainer (GTK4)** и во внутриигровом оверлее **REFramework** (`Insert` → `Script Generated UI` → `PRAGMATA Linux Trainer`), с живой двусторонней синхронизацией и телеметрией (HP, трастер, шкала взлома, картриджи, ресурсы):

| Раздел | Функции |
|---|---|
| **Бой и выживание** | 1. God Mode / Игнорировать удары • 2. Бесконечное здоровье (HP) • 3. Бесконечный трастер • 4. Максимальная шкала взлома • 5. Бесконечные картриджи ремонта (+ кнопка пополнения) |
| **Оружие** | 6. Бесконечные патроны • 7. Без отдачи (No Recoil) • 8. Скорострельность и быстрая перезарядка (Rapid Fire) |
| **Взлом, урон и защита** | 9. Бесконечное время взлома • 10. Супер-урон взлома • 11. Множитель урона взлома • 12. Супер-урон / One Hit Kill • 13. Множитель урона оружия • 14. Множитель защиты |
| **Характеристики, таймеры и скорость** | 15. Изменить / зафиксировать Max HP • 16. Изменить / зафиксировать Max Thrust • 17. Заморозить таймер головоломок • 18. Заморозить таймер тренировок/миссий • 19. Скорость игры (Game Speed) |
| **Ресурсы и валюты** | 20–21. Луноволокно (Lunafilament) — задать / множитель • 22–23. Компоненты для улучшения (Upgrade Components) — задать / множитель • 24–25. Чистый лунит (Pure Lunum) — задать / множитель • 26–27. Жетон Кубика (Cabin Coins) — задать / множитель |

---

## Переменные окружения (опционально)

- `PROTON_PATH=/path/to/proton` — указать конкретную сборку Proton или GE-Proton вручную.
- `STEAM_COMPAT_DATA_PATH=/path/to/prefix` — задать свой путь к префиксу Wine/Proton (по умолчанию `~/.local/share/proton-prefixes/pragmata`).
- `PRAGMATA_GPU="NVIDIA GeForce ..."` — принудительно выбрать видеокарту для `vkd3d-proton` и `DXVK`.
- `PRAGMATA_NO_GAMEMODE=1` — отключить автоматический запуск через `gamemoderun` (включён по умолчанию, если установлен `gamemode`).
- `PRAGMATA_DISABLE_WINE_DETECTION=1` — передать игре `/WineDetectionEnabled:False` (актуально для RTX-карт, если заблокированы Ray Tracing / Path Tracing; на GTX 10xx включать не нужно).
- `./run_pragmata.sh --dry-run` — проверить автоопределение Steam, Proton, GPU и префикса без запуска игры.
- `./setup.sh --force-proton` — обновить **GE-Proton** до последнего релиза.
- `./setup.sh --force-reframework` — обновить `dinput8.dll` до самого свежего REFramework nightly.

### Почему настройки графики могут быть заблокированы в меню?
- **Настройки качества** (`Texture Quality`, `Mesh Quality`, `Shadow Quality`, `Global Illumination`, `Effects Quality`, `Hair Quality`, `Video Quality`) имеют флаг `onlyTitle=true` — в RE Engine их можно менять **только из главного меню (Title Screen)** до загрузки сохранения, а во время паузы в игре они серые.
- **Anti-Aliasing** и **Dynamic Resolution** блокируются, пока включён апскейлер (`FSR1` / `FSR3` / `DLSS`).
- **Ray Tracing / Path Tracing / DLSS** недоступны на видеокартах без RT/Tensor-ядер (например, GTX 10-й серии) — для них оптимальнее всего `UpscalingAlgorithm=FSR3` (`Quality`) + `StrandHair=HairCard`.
- Лаунчер автоматически включает увеличенный дисковый кеш шейдеров NVIDIA (10 ГБ) и постоянный `VKD3D_SHADER_CACHE_PATH` для снижения статтеров.

---

## Примечание

- Бинарный файл `dinput8.dll` (REFramework) и архив **GE-Proton** не хранятся в репозитории — `./setup.sh` скачивает их напрямую из официальных релизов [praydog/REFramework-nightly](https://github.com/praydog/REFramework-nightly/releases) и [GloriousEggroll/proton-ge-custom](https://github.com/GloriousEggroll/proton-ge-custom/releases).
- Трейнер предназначен исключительно для одиночной игры (single-player). Лицензия кода в репозитории: **MIT**.
