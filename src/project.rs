//! Operations exposed to an MCP peer. The launcher fixes the working directory.
//! Accept a single visible file name, never a path sent by the client.
use super::{Job, Output, Stage, render};
use std::ffi::{OsStr, OsString};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::Path;

const MAX_SOURCE: usize = 2 * 1024 * 1024;
const MAX_REPLY: usize = 128 * 1024;
const DARWIN_NOFOLLOW: i32 = 0x100;
const DARWIN_NONBLOCK: i32 = 0x4;

fn name<'a>(arg: &'a OsStr, extension: &str) -> Result<&'a str, String> {
    let raw = arg.to_str().ok_or("Expected a UTF-8 filename")?;
    let lower = raw.to_ascii_lowercase();
    let accepted = match extension {
        ".html" => [".html", ".htm", ".svg"].iter().any(|suffix| lower.ends_with(suffix)),
        _ => lower.ends_with(extension),
    };
    if raw.starts_with('.') || raw.contains(['/', '\\', ':']) ||
        raw.chars().any(char::is_control) || raw.len() > 220 ||
        !accepted {
        let kind = if extension == ".html" { "HTML or SVG" } else { extension };
        return Err(format!("Expected a plain, visible {kind} filename inside the project"));
    }
    Ok(raw)
}

fn file(name: &str) -> Result<File, String> {
    let f = OpenOptions::new().read(true).custom_flags(DARWIN_NOFOLLOW | DARWIN_NONBLOCK)
        .open(name).map_err(|e| format!("{name}: {e}"))?;
    let meta = f.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.nlink() != 1 || meta.len() > MAX_SOURCE as u64 {
        return Err("Expected a regular, unlinked HTML or SVG file up to 2 MiB".into());
    }
    Ok(f)
}

fn source(input: impl Read) -> Result<String, String> {
    let mut value = String::new();
    input.take((MAX_SOURCE + 1) as u64).read_to_string(&mut value)
        .map_err(|e| format!("Cannot read UTF-8 source: {e}"))?;
    if value.len() > MAX_SOURCE { return Err("Source exceeds 2 MiB".into()); }
    Ok(value)
}

fn save(dest: &str, value: &str) -> Result<(), String> {
    if value.trim().is_empty() || value.len() > MAX_SOURCE || value.contains('\0') {
        return Err("Expected 1 byte to 2 MiB of HTML or SVG without NUL characters".into());
    }
    let path = Path::new(dest);
    let mut stage = Stage::create(path)?;
    let mut output = OpenOptions::new().write(true).create_new(true).mode(0o600)
        .open(&stage.file).map_err(|e| e.to_string())?;
    output.write_all(value.as_bytes()).and_then(|_| output.sync_all())
        .map_err(|e| e.to_string())?;
    stage.publish(path)
}

fn patched(value: &str, before: &str, after: &str) -> Result<String, String> {
    if before.is_empty() || before == after { return Err("Provide a nonempty, distinct match".into()); }
    let offset = value.find(before).ok_or("No exact match. Re-read this source.")?;
    if value.rfind(before) != Some(offset) {
        return Err("Ambiguous match. Include more surrounding text.".into());
    }
    Ok(value.replacen(before, after, 1))
}

fn number(value: &OsStr) -> Result<usize, String> {
    value.to_str().and_then(|s| s.parse().ok()).filter(|x| *x > 0)
        .ok_or_else(|| "Line numbers and counts start at 1".into())
}

pub fn run(args: &[OsString]) -> Result<(), String> {
    let action = args.first().and_then(|s| s.to_str()).unwrap_or("");
    match (action, args) {
        ("list", [_]) => {
            let mut sources = Vec::new();
            for entry in fs::read_dir(".").map_err(|e| e.to_string())? {
                let entry = entry.map_err(|e| e.to_string())?;
                let Some(s) = entry.file_name().into_string().ok() else { continue };
                if name(OsStr::new(&s), ".html").is_ok()
                    && entry.file_type().is_ok_and(|t| t.is_file()) && file(&s).is_ok() {
                    sources.push(s);
                    if sources.len() > 512 { return Err("Over 512 sources. Use a smaller project.".into()); }
                }
            }
            sources.sort();
            for item in sources { println!("{item}"); }
            Ok(())
        }
        ("read", [_, src, line, count]) => {
            let text = source(file(name(src, ".html")?)?)?;
            let start = number(line)? - 1;
            let count = number(count)?;
            let part: String = text.split_inclusive('\n').skip(start).take(count).collect();
            if part.len() > MAX_REPLY { return Err("Select fewer lines (128 KiB per read)".into()); }
            print!("{part}");
            Ok(())
        }
        ("create", [_, dest]) => save(name(dest, ".html")?, &source(std::io::stdin())?),
        ("patch", [_, src, dest]) => {
            let src = source(file(name(src, ".html")?)?)?;
            let change = source(std::io::stdin())?;
            let (before, after) = change.split_once('\0').ok_or("Expected a pair of strings")?;
            save(name(dest, ".html")?, &patched(&src, before, after)?)
        }
        ("render" | "frame", _) => {
            let job = Job::parse(args)?;
            let ext = match job.output {
                Output::Still => ".png",
                Output::Movie if matches!(job.format, "h264" | "hevc10") => ".mp4",
                Output::Movie if job.format == "webp" => ".webp",
                Output::Movie => ".mov",
            };
            name(job.destination.as_os_str(), ext)?;
            let project = File::open(".").map_err(|e| e.to_string())?;
            project.try_lock().map_err(|e| format!("Project is busy or cannot be locked: {e}"))?;
            let html = source(file(name(job.source.as_os_str(), ".html")?)?)?;
            render(job, html, true, true)
        }
        _ => Err("Invalid project command".into()),
    }
}
