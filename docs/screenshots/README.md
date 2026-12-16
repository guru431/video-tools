# Video Tools v22 · Screenshots / Скриншоты

[English overview](../../README.md#screenshots) · [Русское описание](../../README.ru.md#скриншоты)

These are captures of the Windows apps with fictional filenames and local test media. The contact sheet is the converter's PNG output. The programs ran with separate demo settings and no personal accounts.

Здесь показаны окна программ для Windows с вымышленными именами файлов и локальными тестовыми роликами. Лист кадров — готовый PNG из конвертера. Программы запускались с отдельными демонстрационными настройками без личных аккаунтов.

| Screen / Окно | What to try / Как повторить |
| --- | --- |
| [Video Converter](converter.png) | Select four clips. Set the start to two seconds, the length to five seconds and audio tracks to All. Encode as H.264 in MP4.<br><br>Выберите четыре ролика, задайте начало в 2 секунды, длительность 5 секунд и «Звук видео → Все». Запустите кодирование H.264 в MP4. |
| [Batch selection / Состав пакета](batch.png) | Open Batch contents, clear one of five checkboxes and select a recording with two audio tracks to inspect the language tags.<br><br>Откройте «Состав пакета», снимите одну из пяти отметок и выберите запись с двумя дорожками. Внизу видны их языки. |
| [Video Downloader](downloader.png) | Add three direct links to locally served MP4 clips. Start the download and wait for the queue summary.<br><br>Добавьте три прямые ссылки на MP4 с локального веб-сервера. Нажмите «Начать загрузку» и дождитесь итоговой сводки. |
| [Video Downloader R](downloader-rust.png) | Download the demo clips in audio-only mode as MP3. Add a playlist and set the range to 2–6. The example playlist stays in the queue.<br><br>Скачайте звук из тестовых роликов в MP3. Добавьте плейлист с диапазоном 2–6. На снимке демонстрационный плейлист остаётся в очереди. |

## Contact sheet / Лист кадров

[![Twelve frames with timestamps / Двенадцать кадров с таймкодами](contact-sheet.png)](contact-sheet.png)

To reproduce the cover, use FFmpeg's built-in Mandelbrot source. The command creates a 24-second video in the current folder. Select this video in the converter and follow [Make a contact sheet](../../README.md#make-a-contact-sheet).

Для обложки использован встроенный в FFmpeg генератор множества Мандельброта. Команда создаёт 24-секундный ролик в текущей папке. Выберите его в конвертере и следуйте инструкции [«Как сделать лист кадров»](../../README.ru.md#как-сделать-лист-кадров).

```bash
ffmpeg -f lavfi -i "mandelbrot=size=512x288:rate=2:end_pts=48:end_scale=0.000001:maxiter=960:inner=black" \
  -t 24 -vf "format=gray,format=gbrp,curves=r='0/0.035 0.3/0.25 0.55/0.30 0.76/0.08 1/0.74':g='0/0.05 0.3/0.09 0.55/0.34 0.76/0.8 1/1':b='0/0.12 0.3/0.65 0.55/1 0.76/0.87 1/0.88'" \
  -pix_fmt yuv420p -c:v libx264 -crf 16 Coast.mp4
```
