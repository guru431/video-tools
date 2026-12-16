mod native;
use crate::{
    bundle::*,
    config::*,
    jobs::*,
    process::{command, execute},
    translate::Mix,
    wide,
};
use anyhow::{Result, ensure};
use native::*;
use std::{
    env,
    path::{Path, PathBuf},
    ptr::null_mut,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, Sender},
    },
    thread,
};
use windows_sys::Win32::{
    Foundation::*,
    Media::Audio::*,
    UI::{Controls::*, Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

const TITLE: &str = "Video Downloader (yt-dlp) v22";
const IDLE: &str = "Готов к загрузке";
const LINK_BLUE: u32 = 0xe16941;
const VERSION: i32 = 101;
const CHECK: i32 = 102;
const DOCTOR: i32 = 103;
const LINK: i32 = 104;
const URL: i32 = 105;
const PASTE: i32 = 106;
const ADD: i32 = 107;
const QUEUE: i32 = 108;
const REMOVE: i32 = 109;
const CLEAR: i32 = 110;
const FOLDER: i32 = 111;
const BROWSE: i32 = 112;
const QUALITY: i32 = 113;
const FORMAT: i32 = 114;
const AUDIO_FMT: i32 = 115;
const SB: i32 = 116;
const SUB_MODE: i32 = 117;
const FIRST: i32 = 118;
const LAST: i32 = 119;
const FROM_ON: i32 = 120;
const FROM: i32 = 121;
const TO_ON: i32 = 122;
const TO: i32 = 123;
const EXACT: i32 = 124;
const PROXY_KIND: i32 = 125;
const HOST: i32 = 126;
const PORT: i32 = 127;
const USER: i32 = 128;
const PASS: i32 = 129;
const COOKIES: i32 = 130;
const BROWSER: i32 = 131;
const COOKIE_PATH: i32 = 132;
const COOKIE_BROWSE: i32 = 133;
const TRANSLATE: i32 = 134;
const LANG: i32 = 135;
const MODE: i32 = 136;
const VOICE: i32 = 137;
const WARN: i32 = 138;
const PROGRESS: i32 = 139;
const LOG: i32 = 140;
const STATUS: i32 = 141;
const COMMAND: i32 = 142;
const START: i32 = 143;
const STOP: i32 = 144;
const CLEAR_LOG: i32 = 145;
const EXIT: i32 = 146;
const ORIGINAL: i32 = 147;
const TRANSLATION: i32 = 148;
const PLAY: i32 = 149;
const APPLY: i32 = 150;
const CANCEL: i32 = 151;

fn layout(w: &mut Window, s: &Settings) -> Result<()> {
    w.child(VERSION, "STATIC", "yt-dlp: ...", [22, 18, 200, 20], 0, REG);
    w.child(LINK, "STATIC", "", [228, 20, 194, 20], 0x100, SMALL);
    w.button(DOCTOR, "Проверить окружение", [426, 15, 182, 25]);
    w.button(CHECK, "Проверить обновления", [618, 15, 182, 25]);
    w.child(0, "STATIC", "URL видео:", [22, 50, 108, 20], 0, BOLD);
    w.edit(URL, "", 130, 50, 438);
    w.button(PASTE, "Вставить список", [576, 50, 112, 25]);
    w.button(ADD, "Добавить  ↵", [694, 50, 106, 25]);
    w.child(
        QUEUE,
        "LISTBOX",
        "",
        [20, 85, 666, 74],
        WS_HSCROLL | WS_VSCROLL | WS_TABSTOP | (LBS_NOTIFY | LBS_NOINTEGRALHEIGHT) as u32,
        MONO,
    );
    w.button(REMOVE, "Удалить", [694, 85, 106, 36]);
    w.button(CLEAR, "Очистить", [694, 127, 106, 36]);
    w.label("Папка:", 20, 175, 110);
    w.edit(FOLDER, &s.folder.to_string_lossy(), 130, 175, 556);
    w.button(BROWSE, "Обзор...", [694, 175, 106, 25]);
    w.label("Качество:", 20, 205, 110);
    w.combo(
        QUALITY,
        &[
            "Только аудио",
            "360p",
            "480p",
            "720p",
            "1080p",
            "1440p",
            "2160p",
            "Субтитры (RU)",
            "Субтитры (EN)",
        ],
        s.quality,
        130,
        205,
        220,
    );
    w.label("Формат:", 360, 205, 65);
    w.combo(FORMAT, &FORMATS, s.format, 425, 205, 235);
    w.label("Аудио:", 20, 235, 110);
    w.combo(AUDIO_FMT, &AUDIO, s.audio, 130, 235, 90);
    w.label("SponsorBlock:", 230, 235, 95);
    w.combo(SB, &SPONSOR, s.sponsor, 325, 235, 90);
    w.label("Субтитры:", 425, 235, 70);
    w.combo(SUB_MODE, &SUBS, s.subs, 495, 235, 90);
    w.label("Плейлист с:", 20, 265, 110);
    w.edit(FIRST, "", 130, 265, 50);
    w.label("по:", 185, 265, 30);
    w.edit(LAST, "", 215, 265, 50);
    w.label("Фрагмент с:", 20, 295, 110);
    w.check(FROM_ON, "", s.trim[0], [130, 299, 18, 18]);
    w.edit(FROM, &s.times[0], 152, 295, 75);
    w.label("по:", 234, 295, 30);
    w.check(TO_ON, "", s.trim[1], [264, 299, 18, 18]);
    w.edit(TO, &s.times[1], 286, 295, 75);
    w.check(
        EXACT,
        "Точная обрезка (потребуется перекодирование)",
        s.exact,
        [376, 297, 350, 22],
    );
    w.tooltips(&[
        (FROM, "Формат: ЧЧ:ММ:СС, М:СС или секунды. Галочкой можно выключить.\r\nЕсли выкл — качать с начала ролика."),
        (TO, "Формат: ЧЧ:ММ:СС, М:СС или секунды. Галочкой можно выключить.\r\nЕсли выкл — качать до конца ролика."),
        (EXACT, concat!(
            "Без этого фрагмент режется по ближайшему ключевому кадру:\r\n",
            " быстро (без перекодирования), но границы могут уехать на ±1-10 сек.\r\n",
            "С галочкой: перекодируются только концы фрагмента — точно до секунды,\r\n",
            "но медленнее и небольшая потеря качества на стыках."
        )),
    ]);
    w.label("Прокси:", 20, 325, 110);
    w.choice(PROXY_KIND, &PROXY, &s.proxy.kind, 130, 325, 75);
    w.label("://", 210, 325, 18);
    w.edit(HOST, &s.proxy.host, 228, 325, 210);
    w.label(":", 441, 325, 10);
    w.edit(PORT, &s.proxy.port, 451, 325, 55);
    w.edit(USER, &s.proxy.user, 516, 325, 130);
    w.edit(PASS, &s.proxy.pass, 656, 325, 144);
    w.label("Cookies:", 20, 355, 110);
    w.combo(
        COOKIES,
        &["Без cookies", "Из браузера", "Из файла"],
        s.cookies,
        130,
        355,
        150,
    );
    w.choice(
        BROWSER,
        &["chrome", "firefox", "edge"],
        &s.browser,
        290,
        355,
        120,
    );
    w.edit(COOKIE_PATH, &s.cookie_file, 290, 355, 400);
    w.button(COOKIE_BROWSE, "Обзор...", [700, 355, 90, 25]);
    w.check(
        TRANSLATE,
        "AI-перевод аудио",
        s.translate,
        [20, 385, 150, 20],
    );
    w.label("Язык:", 190, 385, 50);
    w.combo(LANG, &LANGS, s.lang, 240, 385, 60);
    w.label("Режим:", 320, 385, 55);
    w.combo(
        MODE,
        &["2 дорожки", "Смешать", "Заменить"],
        s.mode,
        375,
        385,
        130,
    );
    w.label("Голос:", 525, 385, 55);
    w.combo(VOICE, &VOICES, s.voice, 580, 385, 90);
    w.child(WARN, "STATIC", "", [675, 387, 134, 20], 0, REG);
    w.child(
        PROGRESS,
        "msctls_progress32",
        "",
        [20, 415, 780, 20],
        0,
        REG,
    );
    w.log_box();
    w.child(
        STATUS,
        "STATIC",
        "Подготовка инструментов...",
        [22, 665, 780, 20],
        0,
        REG,
    );
    w.child(0, "STATIC", "Команда:", [20, 689, 60, 17], 0, SMALL);
    w.child(
        COMMAND,
        "EDIT",
        "",
        [82, 687, 718, 20],
        WS_TABSTOP | (ES_READONLY | ES_AUTOHSCROLL) as u32,
        CMD_FONT,
    );
    w.child(
        START,
        "BUTTON",
        "Начать загрузку",
        [20, 712, 186, 35],
        WS_TABSTOP | BS_OWNERDRAW as u32,
        BOLD,
    );
    w.button(STOP, "Остановить", [218, 712, 186, 35]);
    w.button(CLEAR_LOG, "Очистить лог", [416, 712, 186, 35]);
    w.button(EXIT, "Выход", [614, 712, 186, 35]);
    for id in VERSION..=EXIT {
        ensure!(!w.id(id).is_null(), "Не удалось создать элемент формы {id}")
    }
    for id in [START, STOP, CHECK, DOCTOR] {
        w.enable(id, false)
    }
    Ok(())
}

pub fn error(msg: &str) {
    unsafe {
        MessageBoxW(
            null_mut(),
            wide(msg).as_ptr(),
            wide(TITLE).as_ptr(),
            MB_ICONERROR,
        );
    }
}

struct Batch {
    index: usize,
    retry: bool,
    translate: bool,
    stop: Arc<AtomicBool>,
    success: usize,
    failed: usize,
    skipped: usize,
    warned: bool,
}
impl Batch {
    fn number(&self, total: usize) -> String {
        if self.retry {
            "1/1".into()
        } else {
            format!("{}/{total}", self.index + 1)
        }
    }
}

struct App {
    w: Window,
    base: PathBuf,
    defaults: Settings,
    tools: Option<Tools>,
    tx: Sender<Event>,
    rx: Receiver<Event>,
    version: String,
    link: String,
    items: Vec<Item>,
    batch: Option<Batch>,
    closing: bool,
    pending: Vec<(String, u32)>,
    percent: usize,
    status: String,
    title: String,
    command: String,
    restore: bool,
}

impl App {
    fn settings(&self) -> Settings {
        let w = &self.w;
        Settings {
            folder: self.base.join(w.get(FOLDER).trim()),
            quality: w.index(QUALITY),
            format: w.index(FORMAT),
            audio: w.index(AUDIO_FMT),
            sponsor: w.index(SB),
            subs: w.index(SUB_MODE),
            first: w.get(FIRST).trim().into(),
            last: w.get(LAST).trim().into(),
            trim: [w.checked(FROM_ON), w.checked(TO_ON)],
            times: [w.get(FROM).trim().into(), w.get(TO).trim().into()],
            exact: w.checked(EXACT),
            proxy: Proxy {
                kind: w.get(PROXY_KIND),
                host: w.get(HOST),
                port: w.get(PORT),
                user: w.get(USER),
                pass: w.get(PASS),
            },
            cookies: w.index(COOKIES),
            browser: w.get(BROWSER),
            cookie_file: w.get(COOKIE_PATH),
            translate: w.checked(TRANSLATE),
            lang: w.index(LANG),
            voice: w.index(VOICE),
            mode: w.index(MODE),
            ..self.defaults.clone()
        }
    }

    fn log(&mut self, line: impl Into<String>, color: u32) {
        if self.w.minimized() {
            self.restore = true;
            self.pending.push((line.into(), color));
            if self.pending.len() > 2000 {
                self.pending.drain(..1000);
            }
        } else {
            self.w.append(&line.into(), color)
        }
    }
    fn progress(&mut self) {
        if self.w.minimized() {
            self.restore = true;
            return;
        }
        self.w.send(PROGRESS, PBM_SETPOS, self.percent, 0);
        self.w.set(STATUS, &self.status);
        self.w.title(&self.title);
    }
    fn repaint(&mut self) {
        if self.restore && !self.w.minimized() {
            self.restore = false;
            self.progress();
            self.w.set(COMMAND, &self.command);
            for (s, color) in self.pending.drain(..) {
                self.w.append(&s, color)
            }
            for i in 0..self.items.len() {
                self.row(i);
            }
            self.controls();
        }
    }
    fn selection(&self) -> usize {
        self.w.send(QUEUE, LB_GETCURSEL, 0, 0) as usize
    }
    fn select(&self, idx: usize) {
        self.w.send(QUEUE, LB_SETCURSEL, idx, 0);
        self.controls();
    }
    fn row(&mut self, idx: usize) {
        if self.w.minimized() {
            self.restore = true;
            return;
        }
        let selected = self.selection();
        let top = self.w.send(QUEUE, LB_GETTOPINDEX, 0, 0);
        let label = self.items[idx].display();
        self.w.send(QUEUE, LB_DELETESTRING, idx, 0);
        self.w
            .send(QUEUE, LB_INSERTSTRING, idx, wide(&label).as_ptr() as _);
        self.w.send(QUEUE, LB_SETCURSEL, selected, 0);
        self.w.send(QUEUE, LB_SETTOPINDEX, top as usize, 0);
        let extent = self.w.send(QUEUE, LB_GETHORIZONTALEXTENT, 0, 0);
        self.w.send(
            QUEUE,
            LB_SETHORIZONTALEXTENT,
            (extent as usize).max(label.encode_utf16().count() * 8),
            0,
        );
    }
    fn controls(&self) {
        let w = &self.w;
        if w.minimized() {
            return;
        }
        let playlist = self.items.get(self.selection()).is_some_and(|x| x.list);
        for id in [FIRST, LAST] {
            w.enable(id, playlist)
        }
        for id in [HOST, PORT, USER, PASS] {
            w.enable(id, w.index(PROXY_KIND) != 0)
        }
        w.visible(BROWSER, w.index(COOKIES) == 1);
        for id in [COOKIE_PATH, COOKIE_BROWSE] {
            w.visible(id, w.index(COOKIES) == 2)
        }
        let missing = w.checked(TRANSLATE)
            && self
                .tools
                .as_ref()
                .is_some_and(|t| !t.paths[FFMPEG].is_file());
        w.set(
            WARN,
            if missing {
                "ffmpeg не найден!"
            } else {
                ""
            },
        );
        let busy = self.batch.is_some();
        w.enable(START, !busy && self.tools.is_some());
        w.enable(
            STOP,
            self.batch
                .as_ref()
                .is_some_and(|b| !b.stop.load(Ordering::Acquire)),
        );
        for id in [REMOVE, CLEAR] {
            w.enable(id, !busy)
        }
        for id in [PASTE, URL, ADD] {
            w.enable(id, !self.batch.as_ref().is_some_and(|b| b.retry))
        }
    }
    fn add(&mut self, raw: &str, pasted: bool) {
        if self.batch.as_ref().is_some_and(|b| b.retry) {
            return;
        }
        let mut added = 0;
        let mut dup = 0;
        let mut invalid = Vec::new();
        for (i, line) in raw.lines().enumerate() {
            let url = line.trim();
            if url.is_empty() {
                continue;
            }
            if self.items.iter().any(|e| e.url == url) {
                dup += 1;
                continue;
            }
            let mode = self.defaults.playlist;
            let item = Item::parse(url, mode, || {
                self.w.alert(
                    "Выбор загрузки",
                    &format!("Загрузить весь плейлист?\nДа — весь список с заданным диапазоном, без перевода.\nНет — только этот ролик.\n{url}"),
                    MB_YESNO | MB_ICONQUESTION | if mode == 1 { MB_DEFBUTTON2 } else { 0 },
                )
            });
            if let Some(item) = item {
                let idx = self.items.len();
                self.items.push(item);
                self.row(idx);
                self.select(idx);
                added += 1;
            } else {
                invalid.push((i + 1).to_string())
            }
        }
        if pasted {
            let mut line = format!("Добавлено: {added}. Дубликатов: {dup}.");
            if !invalid.is_empty() {
                line.push_str(&format!(" Ошибочные строки: {}.", invalid.join(", ")))
            }
            self.log(line, WHITE)
        } else {
            if !invalid.is_empty() {
                self.w.alert(
                    "Некорректная ссылка",
                    "Ожидается ссылка вида https://...\n\nGUI принимает только адреса видео, не опции yt-dlp.",
                    MB_ICONWARNING,
                );
            }
            if added > 0 {
                self.w.set(URL, "")
            } else {
                self.w.send(URL, EM_SETSEL, 0, -1);
            }
            self.w.focus(URL);
        }
    }

    fn menu(&mut self, pos: isize) {
        let index = self.w.hit(pos) as usize;
        self.select(index);
        let Some(item) = self.items.get(index) else {
            return;
        };
        let retry = self.batch.is_none() && item.status == "в архиве" && !item.list;
        let files: Vec<_> = item.files.iter().filter(|p| p.is_file()).cloned().collect();
        if !retry && files.is_empty() {
            return;
        }
        match self.w.popup(pos, retry, &files) {
            0 => {}
            1 if retry => self.start(Some(index)),
            n if n >= 2 => {
                if let Some(file) = files.get(n - 2) {
                    let _ = command(Path::new("explorer.exe"))
                        .arg("/select,")
                        .arg(file)
                        .spawn();
                }
            }
            _ => {}
        }
    }

    fn start(&mut self, retry: Option<usize>) {
        if self.batch.is_some() {
            return;
        }
        let Some(tools) = self.tools.as_ref() else {
            return;
        };
        if self.items.is_empty() {
            self.w.alert(
                "Ошибка",
                "Добавьте хотя бы один URL в очередь",
                MB_ICONWARNING,
            );
            return;
        }
        if self.w.get(FOLDER).trim().is_empty() {
            self.w
                .alert("Ошибка", "Укажите папку для сохранения", MB_ICONWARNING);
            return;
        }
        let s = self.settings();
        let indices = if let Some(i) = retry {
            i..i + 1
        } else {
            0..self.items.len()
        };
        let list = indices.clone().find(|&i| self.items[i].list);
        self.w.highlight(0);
        if let Some(bad) = s.invalid_range(list.is_some()) {
            if bad < 2
                && let Some(i) = list
            {
                self.select(i)
            }
            self.w.highlight([FIRST, LAST, FROM, TO][bad]);
            self.log(
                "Проверьте выделенную границу. Используйте положительные номера и время в формате чч:мм:сс. Конец должен быть позже начала.",
                RED,
            );
            return;
        }
        let mut translate = s.translate && indices.clone().any(|i| !self.items[i].list);
        if translate && !(1..=6).contains(&s.quality) {
            let reason = if s.quality == 0 {
                "не поддерживается для загрузки только аудио"
            } else {
                "неприменим к режиму «только субтитры»"
            };
            if !self.w.alert(
                "AI-перевод несовместим с режимом",
                &format!("AI-перевод {reason} — он будет пропущен для всех URL в очереди.\n\nПродолжить без перевода?"),
                MB_ICONWARNING | MB_YESNO,
            ) {
                return;
            }
            translate = false;
        }
        if let Err(e) = tools.preflight(translate, s.mode == 0) {
            self.w
                .alert("Проверка окружения", &e.to_string(), MB_ICONERROR);
            return;
        }
        self.w.set(LOG, "");
        self.pending.clear();
        for index in indices {
            self.items[index].status = "ожидает";
            self.items[index].files.clear();
            self.row(index);
        }
        self.log(storage(&s.folder), WHITE);
        self.batch = Some(Batch {
            index: retry.unwrap_or(0),
            retry: retry.is_some(),
            translate,
            stop: Arc::default(),
            success: 0,
            failed: 0,
            skipped: 0,
            warned: false,
        });
        self.controls();
        self.next()
    }

    fn next(&mut self) {
        let b = self.batch.as_ref().unwrap();
        let (index, retry) = (b.index, b.retry);
        let mut s = self.settings();
        s.translate = b.translate;
        let job = Job {
            tools: self.tools.clone().unwrap(),
            s,
            stop: b.stop.clone(),
            tx: self.tx.clone(),
        };
        self.items[index].status = "загрузка";
        let item = self.items[index].clone();
        let number = b.number(self.items.len());
        self.row(index);
        self.log(
            format!("\n═══ [{number}] [{}]  {}", item.platform, item.url),
            CYAN,
        );
        self.downloading(0);
        thread::spawn(move || job.run(item, retry));
    }
    fn downloading(&mut self, pct: usize) {
        if let Some(b) = &self.batch {
            let n = b.number(self.items.len());
            let suffix = if pct == 0 {
                String::new()
            } else {
                format!("  {pct}%")
            };
            self.status = format!("Загрузка {n}  [{}]{suffix}", self.items[b.index].platform);
            self.title = format!("{TITLE}  [{n}]{suffix}");
            self.percent = pct;
            self.progress();
        }
    }
    fn done(&mut self, item: Item) {
        let Some(mut b) = self.batch.take() else {
            return;
        };
        match item.status {
            "готово" => b.success += 1,
            "в архиве" => b.skipped += 1,
            "остановлено" => {}
            _ => b.failed += 1,
        }
        self.items[b.index] = item;
        self.row(b.index);
        let stopped = b.stop.load(Ordering::Acquire);
        if !stopped && !b.retry && b.index + 1 < self.items.len() {
            b.index += 1;
            self.batch = Some(b);
            self.next();
            return;
        }
        let label = if stopped {
            "Остановлено"
        } else if b.failed > 0 {
            "Завершено с ошибками"
        } else if b.success == 0 {
            "Нет новых файлов"
        } else {
            "Готово"
        };
        let total = if b.retry { 1 } else { self.items.len() };
        let mut summary = if stopped {
            format!("═══ Остановлено  |  Загружено: {}", b.success)
        } else {
            format!("═══ {label}. Успешно: {}/{total}", b.success)
        };
        if b.skipped > 0 {
            summary.push_str(&format!("  |  Пропущено (в архиве): {}", b.skipped))
        }
        if b.failed > 0 {
            summary.push_str(&format!("  |  Ошибки: {}", b.failed))
        }
        self.log(
            format!("\n{summary}"),
            if b.failed > 0 {
                RED
            } else if stopped || b.skipped > 0 {
                YELLOW
            } else {
                GREEN
            },
        );
        self.status = if stopped { label.into() } else { summary };
        self.title = format!("{TITLE} — {label}");
        self.progress();
        self.controls()
    }
    fn stop(&mut self, close: bool) {
        if let Some(b) = &self.batch {
            if close
                && !self.w.alert(
                    "Подтверждение",
                    "Загрузка в процессе. Остановить и выйти?",
                    MB_YESNO | MB_ICONQUESTION,
                )
            {
                return;
            }
            b.stop.store(true, Ordering::Release);
            self.controls();
            self.log("Загрузка остановлена", YELLOW);
        }
        self.closing |= close;
    }

    fn action(&mut self, id: i32) {
        if self.closing {
            return;
        }
        match id {
            ADD => self.add(&self.w.get(URL), false),
            PASTE => self.add(&self.w.clipboard(), true),
            REMOVE if self.batch.is_none() => {
                let idx = self.selection();
                if idx < self.items.len() {
                    self.items.remove(idx);
                    self.w.send(QUEUE, LB_DELETESTRING, idx, 0);
                    self.controls();
                }
            }
            CLEAR if self.batch.is_none() => {
                self.items.clear();
                self.w.send(QUEUE, LB_RESETCONTENT, 0, 0);
                self.w.send(QUEUE, LB_SETHORIZONTALEXTENT, 0, 0);
                self.controls()
            }
            QUEUE | PROXY_KIND | COOKIES | TRANSLATE => self.controls(),
            BROWSE => self.w.browse_folder(),
            COOKIE_BROWSE => self.w.browse_file(),
            START => self.start(None),
            STOP => self.stop(false),
            EXIT => self.stop(true),
            CLEAR_LOG => {
                self.w.set(LOG, "");
                self.pending.clear();
                self.status = IDLE.into();
                self.title = TITLE.into();
                self.percent = 0;
                self.progress();
            }
            DOCTOR => {
                if let Some(tools) = &self.tools {
                    let s = self.settings();
                    let proxy = if s.proxy.enabled() {
                        format!("{}://{}", s.proxy.kind, s.proxy.host)
                    } else {
                        "нет".into()
                    };
                    self.w.alert(
                        "Проверка окружения",
                        &format!(
                            "{}\n\nПрокси: {proxy}\nПапка: {}\n{}",
                            tools.report(),
                            s.folder.display(),
                            storage(&s.folder)
                        ),
                        MB_ICONINFORMATION,
                    );
                }
            }
            CHECK => {
                let proxy = self.settings().proxy;
                self.link.clear();
                self.w.link("", GRAY);
                if proxy.enabled() && proxy.kind.starts_with("socks") {
                    self.w.link("проверка недоступна через SOCKS", GRAY);
                    return;
                }
                self.w.enable(CHECK, false);
                self.w.set(CHECK, "Запрос...");
                let tx = self.tx.clone();
                thread::spawn(move || {
                    let _ = tx.send(Event::Update(crate::update::latest(&proxy)));
                });
            }
            LINK if self.link.starts_with("https://") => self.w.open(&self.link),
            _ => {}
        }
    }

    fn events(&mut self) {
        self.repaint();
        for _ in 0..150 {
            let Ok(event) = self.rx.try_recv() else { break };
            match event {
                Event::Ready(tools) => {
                    for w in &tools.warnings {
                        self.log(w, YELLOW)
                    }
                    self.tools = Some(*tools);
                    self.w.enable(DOCTOR, true);
                    self.progress();
                    self.controls();
                }
                Event::Version(v) => {
                    self.version = v;
                    self.w.set(VERSION, &format!("yt-dlp: {}", self.version));
                    self.w.enable(CHECK, true);
                }
                Event::Update(result) => {
                    self.w.enable(CHECK, true);
                    self.w.set(CHECK, "Проверить обновления");
                    match result {
                        Ok((version, _)) if version == self.version => {
                            self.w.link("обновлений нет", 0x006400)
                        }
                        Ok((version, url)) => {
                            self.link = url;
                            self.w.link(&format!("Скачать {version}"), LINK_BLUE)
                        }
                        Err(e) => {
                            self.w.link("ошибка запроса", 0x2222b2);
                            self.log(format!("Проверка обновлений: {e}"), YELLOW);
                        }
                    }
                }
                Event::Log(line, color) => self.log(line, color),
                Event::Command(cmd) => {
                    self.command = cmd;
                    if self.w.minimized() {
                        self.restore = true
                    } else {
                        self.w.set(COMMAND, &self.command)
                    }
                }
                Event::LongPath => {
                    if let Some(b) = &mut self.batch
                        && !b.warned
                    {
                        b.warned = true;
                        self.log(
                            "ВНИМАНИЕ: путь может превысить лимит Windows даже с минимальными именами. Выберите папку короче.",
                            YELLOW,
                        );
                    }
                }
                Event::Progress(pct) => self.downloading(pct),
                Event::Translating => {
                    if let Some(b) = &self.batch {
                        let i = b.index;
                        self.status = format!("AI-перевод {}...", b.number(self.items.len()));
                        self.items[i].status = "перевод";
                        self.row(i);
                        self.progress();
                    }
                }
                Event::Mix(mix, reply) => {
                    let levels = if self
                        .batch
                        .as_ref()
                        .is_some_and(|b| b.stop.load(Ordering::Acquire))
                    {
                        None
                    } else {
                        match mix_dialog(&self.w, mix) {
                            Ok(value) => value,
                            Err(e) => {
                                self.log(e.to_string(), RED);
                                None
                            }
                        }
                    };
                    if let Some(levels) = levels {
                        self.defaults.levels = levels;
                    }
                    let _ = reply.send(levels);
                }
                Event::Done(item) => self.done(item),
            }
        }
    }

    fn pump(&mut self) {
        let w = self.w.h;
        unsafe {
            SetTimer(w, 1, 50, None);
            let mut msg = MSG::default();
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                match msg.message {
                    ACTION if msg.hwnd == w => self.action(msg.wParam as i32),
                    MENU if msg.hwnd == w => self.menu(msg.lParam),
                    CLOSED if msg.hwnd == w => self.stop(true),
                    WM_TIMER if msg.hwnd == w => self.events(),
                    WM_KEYDOWN
                        if msg.wParam == VK_RETURN as usize && msg.hwnd == self.w.id(URL) =>
                    {
                        self.action(ADD)
                    }
                    WM_KEYDOWN
                        if msg.wParam == VK_RETURN as usize
                            && [
                                START,
                                STOP,
                                CLEAR_LOG,
                                EXIT,
                                ADD,
                                PASTE,
                                REMOVE,
                                CLEAR,
                                BROWSE,
                                COOKIE_BROWSE,
                                DOCTOR,
                                CHECK,
                            ]
                            .contains(&GetDlgCtrlID(msg.hwnd)) =>
                    {
                        self.action(GetDlgCtrlID(msg.hwnd))
                    }
                    _ => {
                        if IsDialogMessageW(w, &msg) == 0 {
                            TranslateMessage(&msg);
                            DispatchMessageW(&msg);
                        }
                    }
                }
                if self.closing && self.batch.is_none() {
                    break;
                }
            }
            KillTimer(w, 1);
        }
    }
}

fn mix_dialog(parent: &Window, mix: Mix) -> Result<Option<[f64; 2]>> {
    let w = Window::new(parent.h, "Сведение звука")?;
    for (i, (id, label)) in [(ORIGINAL, "Оригинал"), (TRANSLATION, "Перевод")]
        .into_iter()
        .enumerate()
    {
        let x = 12 + i as i32 * 190;
        w.label(label, x, 12, 168);
        w.edit(id, &format!("{:.2}", mix.levels[i]), x, 35, 168);
        w.child(
            id + 10,
            "msctls_updown32",
            "",
            [x + 150, 35, 18, 23],
            UDS_ALIGNRIGHT | UDS_ARROWKEYS,
            REG,
        );
        w.send(id + 10, UDM_SETBUDDY, w.id(id) as _, 0);
    }
    w.button(PLAY, "Прослушать 10 с", [12, 82, 140, 32]);
    w.button(APPLY, "Свести", [160, 82, 100, 32]);
    w.button(CANCEL, "Отмена", [270, 82, 105, 32]);
    let (tx, rx) = mpsc::channel::<Result<()>>();
    let stop = Arc::new(AtomicBool::new(false));
    let mut worker = None;
    let mut result = None;
    let silence = || unsafe {
        PlaySoundW(std::ptr::null(), null_mut(), 0);
    };
    unsafe {
        EnableWindow(parent.h, 0);
        w.show();
        SetTimer(w.h, 2, 50, None);
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            match msg.message {
                CLOSED if msg.hwnd == w.h => break,
                WM_KEYDOWN if msg.wParam == VK_ESCAPE as usize => break,
                ACTION if msg.hwnd == w.h => {
                    let id = msg.wParam as i32;
                    if id == CANCEL || id == IDCANCEL {
                        break;
                    }
                    if !matches!(id, PLAY | APPLY | IDOK) || worker.is_some() {
                        continue;
                    }
                    let nums = [ORIGINAL, TRANSLATION].map(|field| {
                        w.get(field)
                            .trim()
                            .replace(',', ".")
                            .parse::<f64>()
                            .unwrap_or(-1.)
                    });
                    if nums.iter().any(|n| !(0.0..=100.0).contains(n)) {
                        w.alert(
                            "Сведение звука",
                            "Введите громкость от 0 до 100.",
                            MB_ICONWARNING,
                        );
                        continue;
                    }
                    if id != PLAY {
                        result = Some(nums);
                        break;
                    }
                    silence();
                    w.enable(PLAY, false);
                    w.enable(APPLY, false);
                    let (tx, mix, stop) = (tx.clone(), mix.clone(), stop.clone());
                    worker = Some(thread::spawn(move || {
                        let _ = tx.send(mix.preview(nums, &stop));
                    }));
                }
                WM_TIMER if msg.hwnd == w.h => {
                    if let Ok(r) = rx.try_recv() {
                        if let Some(handle) = worker.take() {
                            let _ = handle.join();
                        }
                        w.enable(PLAY, true);
                        w.enable(APPLY, true);
                        if let Err(e) = r {
                            w.alert("Прослушивание", &e.to_string(), MB_ICONWARNING);
                        } else if PlaySoundW(
                            wide(&mix.wav.to_string_lossy()).as_ptr(),
                            null_mut(),
                            SND_FILENAME | SND_ASYNC | SND_NODEFAULT,
                        ) == 0
                        {
                            w.alert(
                                "Прослушивание",
                                "Не удалось воспроизвести отрывок.",
                                MB_ICONWARNING,
                            );
                        }
                    }
                }
                _ => {
                    if IsDialogMessageW(w.h, &msg) == 0 {
                        TranslateMessage(&msg);
                        DispatchMessageW(&msg);
                    }
                }
            }
        }
        stop.store(true, Ordering::Release);
        silence();
        if let Some(handle) = worker {
            let _ = handle.join();
        }
        KillTimer(w.h, 2);
        EnableWindow(parent.h, 1);
        SetActiveWindow(parent.h);
    }
    Ok(result)
}

pub fn run() -> Result<()> {
    let base = env::current_exe()?.parent().unwrap().to_path_buf();
    init(&base)?;
    let (defaults, warnings) = Settings::load(&base);
    let mut w = Window::new(null_mut(), TITLE)?;
    layout(&mut w, &defaults)?;
    let (tx, rx) = mpsc::channel();
    let mut app = App {
        w,
        base: base.clone(),
        defaults,
        tools: None,
        tx: tx.clone(),
        rx,
        version: String::new(),
        link: String::new(),
        items: Vec::new(),
        batch: None,
        closing: false,
        pending: Vec::new(),
        percent: 0,
        status: IDLE.into(),
        title: TITLE.into(),
        command: String::new(),
        restore: false,
    };
    app.controls();
    app.w.show();
    app.w.focus(URL);
    for line in warnings {
        app.log(line, YELLOW)
    }
    thread::spawn(move || {
        let tools = Tools::load(base);
        let mut cmd = command(&tools.paths[DLP]);
        cmd.current_dir(&tools.base).arg("--version");
        if tx.send(Event::Ready(Box::new(tools))).is_err() {
            return;
        }
        let mut version = String::new();
        let _ = execute(&mut cmd, &AtomicBool::new(false), 20, |err, s| {
            if !err {
                version = s.trim().into()
            }
        });
        if version.is_empty() {
            version = "н/д".into()
        }
        let _ = tx.send(Event::Version(version));
    });
    app.pump();
    Ok(())
}
