//! Only localize presentation. JSON and terminal event tokens are protocol data.
use std::{collections::HashMap, io::Read, path::Path, sync::OnceLock};

static CHOICE: OnceLock<String> = OnceLock::new();
type Messages = HashMap<String, HashMap<String, String>>;
static CATALOG: OnceLock<Messages> = OnceLock::new();

fn messages() -> &'static Messages {
    CATALOG.get_or_init(|| {
        serde_json::from_str(include_str!("../../../../../locales/messages.json"))
            .expect("validated message catalog")
    })
}

#[cfg(target_os = "macos")]
fn system_zh() -> bool {
    extern "C" {
        fn cd_ui_chinese() -> i32;
    }
    unsafe { cd_ui_chinese() != 0 }
}

#[cfg(windows)]
fn system_zh() -> bool {
    #[link(name = "kernel32")]
    extern "system" {
        fn GetUserDefaultUILanguage() -> u16;
    }
    unsafe { GetUserDefaultUILanguage() & 0x3ff == 4 }
}

#[cfg(not(any(target_os = "macos", windows)))]
fn system_zh() -> bool {
    ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .filter_map(|name| std::env::var(name).ok())
        .find(|s| !s.is_empty())
        .is_some_and(|s| s.to_ascii_lowercase().starts_with("zh"))
}

fn saved(profile: &str) -> Option<String> {
    let mut tag = String::new();
    let file = std::fs::File::open(Path::new(profile).join("language.txt")).ok()?;
    file.take(32).read_to_string(&mut tag).ok()?;
    Some(tag.trim().into())
}

pub fn setup(args: &mut Vec<String>) {
    let flag = if args.first().is_some_and(|s| s == "--lang") && args.len() > 1 {
        args.remove(0);
        Some(args.remove(0))
    } else {
        None
    };
    let selection = flag
        .or_else(|| std::env::var("CROSSDEVICE_LANG").ok())
        .or_else(|| {
            args.first()
                .filter(|_| args.len() >= 3)
                .and_then(|p| saved(p))
        });
    CHOICE.get_or_init(|| match selection.as_deref() {
        Some(tag @ ("zh-CN" | "en-US" | "qps-ploc")) => tag.into(),
        _ if system_zh() => "zh-CN".into(),
        _ => "en-US".into(),
    });
}

pub fn text(key: &str) -> String {
    let lang = CHOICE.get().map(String::as_str).unwrap_or("en-US");
    let Some(pair) = messages().get(key) else {
        return key.into();
    };
    let value = pair.get(lang).unwrap_or(&pair["en-US"]);
    if lang == "qps-ploc" {
        let mut result = String::from("⟦");
        for c in value.chars() {
            result.push(c);
            if "aeiou".contains(c) {
                result.push(c);
            }
        }
        result.push('⟧');
        return result;
    }
    value.to_owned()
}

#[cfg(target_os = "macos")]
pub fn panel() -> std::ffi::CString {
    let data: HashMap<_, _> = messages()
        .keys()
        .filter(|k| k.starts_with("pad."))
        .map(|key| (key, text(key)))
        .collect();
    std::ffi::CString::new(serde_json::to_vec(&data).unwrap()).unwrap()
}

pub fn advice(error: &str) -> String {
    let lower = error.to_ascii_lowercase();
    let key = [
        (
            "missing saved receipt",
            "ui.no_receipt_check_the_inbox_then",
        ),
        (
            "source changed",
            "ui.source_changed_resume_blocked_check_the",
        ),
        ("already exists", "ui.a_file_with_this_name_already"),
        ("disk space", "ui.not_enough_disk_space_free_space"),
        ("space left", "ui.not_enough_disk_space_free_space"),
        ("4 gib", "cli.too_large"),
        ("permission", "ui.cannot_access_this_file_or_folder"),
        ("revoked", "control.revoked"),
        ("denied", "cli.denied"),
        ("timed out", "cli.disconnected"),
        ("connection", "cli.disconnected"),
        ("invalid", "cli.invalid"),
    ]
    .into_iter()
    .find(|(pattern, _)| lower.contains(pattern))
    .map_or("cli.fallback", |(_, key)| key);
    text(key)
}
