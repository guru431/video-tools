use regex_lite::Regex;
use std::{collections::BTreeMap, env};

pub fn parse(text: &str, warnings: &mut Vec<String>) -> BTreeMap<String, String> {
    let mut data = BTreeMap::new();
    let mut section = String::new();
    let vars = Regex::new(r"\$\{([^}]*)\}").unwrap();
    let ident = Regex::new(r"^[A-Za-z_][A-Za-z_0-9]*$").unwrap();
    for line in text.trim_start_matches('\u{feff}').lines().map(str::trim) {
        if line.starts_with('[') && line.ends_with(']') {
            section = line[1..line.len() - 1].to_ascii_lowercase();
            continue;
        }
        if section.is_empty() || line.starts_with(['#', ';']) {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let key = format!("{section}.{}", key.trim().to_ascii_lowercase());
        if data.contains_key(&key) {
            continue;
        }
        let s = value.trim();
        let start = match s.chars().next() {
            Some(q @ ('"' | '\'')) => s[1..].find(q).map_or(s.len(), |i| i + 2),
            _ => 0,
        };
        let mut s = s[..s[start..].find(" #").map_or(s.len(), |i| start + i)]
            .trim()
            .to_string();
        for n in 0..=32 {
            let Some(m) = vars.captures(&s) else { break };
            if n == 32 {
                warnings.push(format!("{key} — превышен лимит 32 подстановок"));
                break;
            }
            if !ident.is_match(&m[1]) {
                warnings.push(format!(
                    "{key} — проверьте подстановку переменных окружения"
                ));
                break;
            }
            let v = env::var(&m[1]).unwrap_or_default();
            if v.is_empty() && !matches!(section.as_str(), "remote" | "asr") {
                warnings.push(format!("Переменная {} не задана", &m[1]))
            }
            if s.len().saturating_add(
                v.len()
                    .saturating_sub(m[0].len())
                    .saturating_mul(s.matches(&m[0]).count()),
            ) > 1_000_000
            {
                warnings.push(format!("{key} — слишком длинное значение"));
                s.clear();
                break;
            }
            s = s.replace(&m[0], &v);
        }
        let mut v = s.trim();
        if v.len() >= 2 && v.starts_with(['"', '\'']) && v.as_bytes().first() == v.as_bytes().last()
        {
            v = &v[1..v.len() - 1];
        }
        data.insert(key, v.into());
    }
    data
}
