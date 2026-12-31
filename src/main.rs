mod job;
mod project;

use job::{Job, Output, USAGE};
use std::env;
use std::fs::{self, DirBuilder};
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};

// Same-volume staging beside the destination, including on disks without
// hard links. Never fall back to a replacing rename or a visible partial copy.
fn move_new(from: &Path, to: &Path) -> std::io::Result<()> {
    use std::ffi::{CString, c_char};
    use std::os::unix::ffi::OsStrExt;
    unsafe extern "C" {
        fn renamex_np(from: *const c_char, to: *const c_char, flags: u32) -> i32;
    }
    const RENAME_EXCL: u32 = 0x00000004; // Darwin sys/stdio.h
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    // SAFETY: both NUL-terminated strings stay alive throughout the call.
    if unsafe { renamex_np(from.as_ptr(), to.as_ptr(), RENAME_EXCL) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

struct Stage {
    dir: PathBuf,
    file: PathBuf,
    extras: Vec<PathBuf>,
    deferred: bool,
    retained: bool,
}

impl Stage {
    fn create(destination: &Path) -> Result<Self, String> {
        Self::with_suffixes(destination, None, true)
    }

    fn with_suffixes(destination: &Path, suffixes: Option<&str>, project: bool) -> Result<Self, String> {
        let parent = destination.parent().ok_or("Missing output folder")?;
        let ticket = if project { env::var("IVGOBO_BATCH_STAGE").ok() } else { None };
        let dir = if let Some(id) = &ticket {
            if id.len() != 32 || !id.bytes().all(|ch| ch.is_ascii_hexdigit()) {
                return Err("Invalid batch staging ID".into());
            }
            parent.join(format!(".ivgobo-publish-{id}"))
        } else {
            parent.join(format!(".ivgobo-{}", std::process::id()))
        };
        let mut extras = Vec::new();
        if let Some(suffixes) = suffixes {
            for suffix in suffixes.split(',').filter(|s| !s.is_empty()) {
                if extras.len() >= 63 || !suffix.starts_with('-') || suffix.len() > 60
                    || !suffix.bytes().all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-')) {
                    return Err("Invalid secondary output name".into());
                }
                let mut name = destination.file_stem().ok_or("Missing output stem")?.to_owned();
                name.push(suffix);
                name.push(".");
                name.push(destination.extension().ok_or("Missing extension")?);
                extras.push(dir.join(name));
            }
        }
        DirBuilder::new().mode(0o700).create(&dir)
            .map_err(|e| format!("Cannot stage export in {}: {e}", parent.display()))?;
        let file = dir.join(destination.file_name().ok_or("Missing output filename")?);
        Ok(Self { dir, file, extras, deferred: ticket.is_some(), retained: false })
    }

    fn probe(&self, destination: &Path) -> Result<(), String> {
        let parent = destination.parent().ok_or("Missing output folder")?;
        // Create every planned name together, catching aliases on this volume
        // (case folding, normalization, split/layer collisions). Drop handles errors.
        for path in self.extras.iter().chain(std::iter::once(&self.file)) {
            let target = parent.join(path.file_name().ok_or("Missing output name")?);
            match target.symlink_metadata() {
                Ok(_) => return Err(format!("Destination already exists: {}", target.display())),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => return Err(format!("Cannot inspect {}: {e}", target.display())),
            }
            fs::File::create_new(path).and_then(|mut f| f.write_all(b"x"))
                .map_err(|e| format!("Cannot stage {}: {e}", target.display()))?;
        }
        let probe = self.dir.join(".publication-test");
        move_new(&self.file, &probe)
            .map_err(|e| format!("Cannot publish without replacement in {}: {e}", self.dir.display()))?;
        for path in std::iter::once(&probe).chain(&self.extras) {
            fs::remove_file(path).map_err(|e| format!("Cannot clear export probe: {e}"))?;
        }
        Ok(())
    }

    fn publish(&mut self, destination: &Path) -> Result<(), String> {
        let parent = destination.parent().ok_or("Missing output folder")?;
        let staged = self.extras.iter().chain(std::iter::once(&self.file));
        for file in staged.clone() {
            let info = file.symlink_metadata().map_err(|e| e.to_string())?;
            if !info.is_file() || info.len() == 0 || info.nlink() != 1 {
                return Err("The renderer produced invalid data".into());
            }
        }
        if self.deferred {
            // The batch owner checkpoints all inode stamps before the first
            // exclusive rename. A dead client cannot expose a partial set here.
            for file in staged {
                fs::File::open(file).and_then(|f| f.sync_all())
                    .map_err(|e| format!("Cannot sync staged output: {e}"))?;
            }
            self.retained = true;
            return Ok(());
        }
        // Publish the primary last. On conflict, move back only unchanged
        // outputs. Exclusive rollback also protects a reused staging name.
        let mut moved: Vec<(&PathBuf, PathBuf, fs::Metadata)> = Vec::new();
        for file in staged {
            let dest = parent.join(file.file_name().ok_or("Missing output name")?);
            match file.symlink_metadata().and_then(|stamp| move_new(file, &dest).map(|_| stamp)) {
                Ok(stamp) => moved.push((file, dest, stamp)),
                Err(error) => {
                    let mut message = format!("Cannot publish {}: {error}", dest.display());
                    for (src, dst, stamp) in moved.into_iter().rev() {
                        let unchanged = dst.symlink_metadata().is_ok_and(|m|
                            m.dev() == stamp.dev() && m.ino() == stamp.ino() &&
                            m.len() == stamp.len() && m.mtime() == stamp.mtime() &&
                            m.mtime_nsec() == stamp.mtime_nsec());
                        if !unchanged || move_new(&dst, src).is_err() {
                            self.retained = true;
                            message.push_str(&format!(" Check {} and {}.", dst.display(), self.dir.display()));
                        }
                    }
                    return Err(message);
                }
            }
        }
        Ok(())
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        if self.retained { return; }
        for file in &self.extras { let _ = fs::remove_file(file); }
        let _ = fs::remove_file(&self.file);
        // A supervised cancellation can kill the worker before Swift unwinds.
        // Its unpublished bakes live only in this job's private staging folder.
        if let Ok(entries) = fs::read_dir(&self.dir) {
            for entry in entries.flatten() {
                let name = entry.file_name();
                let Some(name) = name.to_str() else { continue };
                let token = name.strip_prefix(".bake-").and_then(|s| s.strip_suffix(".part"))
                    .or_else(|| name.strip_prefix(".audio-").and_then(|s| {
                        s.strip_suffix(".mix.mov").or_else(|| s.strip_suffix(".mov"))
                            .or_else(|| s.strip_suffix(".mp4"))
                    }));
                let Some(uuid) = token else { continue };
                if uuid.len() == 36 && uuid.bytes().enumerate().all(|(i, b)| {
                    if matches!(i, 8 | 13 | 18 | 23) { b == b'-' } else { b.is_ascii_hexdigit() }
                }) {
                    let _ = fs::remove_file(entry.path());
                }
            }
        }
        let _ = fs::remove_dir(&self.dir);
    }
}

fn worker() -> Result<Command, String> {
    let exe = env::current_exe().map_err(|e| e.to_string())?;
    let mut child = Command::new(exe.with_file_name("ivgobo-mac"));
    child.env_clear();
    for key in ["HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "TZ", "LC_ALL", "LC_CTYPE",
        "__CF_USER_TEXT_ENCODING", "CFFIXED_USER_HOME", "IVGOBO_MONITOR", "IVGOBO_MONITOR_CHANNEL",
        "IVGOBO_UPDATE_LAB_ROOT", "IVGOBO_LAB_PROJECT", "IVGOBO_BAKE", "IVGOBO_PROGRESS",
        "IVGOBO_JOB_OPTIONS", "IVGOBO_PROJECT_SCOPE", "IVGOBO_SUFFIXES"] {
        if let Some(value) = env::var_os(key) { child.env(key, value); }
    }
    Ok(child)
}

fn render(job: Job, html: String, supervised: bool, project_assets: bool) -> Result<(), String> {
    let started = Instant::now();
    let cancelled = Arc::new(AtomicBool::new(false));
    if supervised {
        // One cancellation channel covers both a direct seek and a cold replay.
        let signal = Arc::clone(&cancelled);
        thread::spawn(move || {
            let _ = std::io::stdin().read(&mut [0]);
            signal.store(true, Ordering::Release);
        });
    }
    let html = Arc::new(html);
    let suffixes = if project_assets { env::var("IVGOBO_SUFFIXES").ok() } else { None };
    for replay in [false, true] {
        if cancelled.load(Ordering::Acquire) { return Err("Export cancelled".into()); }
        let mut stage = Stage::with_suffixes(&job.destination, suffixes.as_deref(), project_assets)?;
        stage.probe(&job.destination)?;
        if attempt(&job, &stage, Arc::clone(&html), project_assets, replay, &cancelled, started)? {
            stage.publish(&job.destination)?;
            println!("{}  {}x{}  {} fps  elapsed={:.3}s", job.destination.display(),
                     job.width, job.height, job.fps, started.elapsed().as_secs_f64());
            return Ok(());
        }
        // Drop the entire unpublished attempt. A cold solver needs a fresh
        // document, encoder and bake streams, including for late cache misses.
    }
    Err("Could not restore the simulation".into())
}

fn attempt(job: &Job, stage: &Stage, html: Arc<String>, project_assets: bool,
           replay: bool, cancelled: &AtomicBool, started: Instant) -> Result<bool, String> {
    let mut process = worker()?;
    if !project_assets {
        process.env_remove("IVGOBO_JOB_OPTIONS").env_remove("IVGOBO_SUFFIXES");
    }
    process.env_remove("IVGOBO_H264_BPS");
    if let Some(bits) = job.bitrate {
        process.env("IVGOBO_H264_BPS", bits.to_string());
    }
    let mut child = process
        .arg(if job.output == Output::Movie { "render" } else { "frame" })
        .env("IVGOBO_SOURCE_NAME", job.source.file_name().ok_or("Missing source")?)
        .arg(&stage.file)
        .args([job.width, job.height, job.fps, job.frames].map(|n| n.to_string()))
        .args((job.output == Output::Movie).then_some(job.format))
        .args((job.output == Output::Movie).then(|| job.start_frame.to_string()))
        .args(replay.then_some("--replay"))
        .args(project_assets.then_some("--project-models"))
        .args(job.source.extension().is_some_and(|e| e.eq_ignore_ascii_case("svg")).then_some("--svg"))
        .stdin(Stdio::piped())
        .spawn().map_err(|e| format!("Cannot start the macOS worker: {e}"))?;
    let mut pipe = child.stdin.take().ok_or("Cannot open input pipe")?;
    let input = thread::spawn(move || pipe.write_all(html.as_bytes()));
    let end = project_assets.then(|| env::var("IVGOBO_END_FRAME").ok()).flatten().and_then(|v| v.parse::<u32>().ok())
        .unwrap_or(0).min(1_000_000).max(job.start_frame + job.frames);
    let limit = Duration::from_secs(45 + u64::from(end) * 2);
    loop {
        if let Some(status) = child.try_wait().map_err(|e| e.to_string())? {
            let can_seek = job.start_frame > 0 || (job.output == Output::Still && job.frames > 1);
            if !replay && can_seek && status.code() == Some(75) {
                let _ = input.join();
                return Ok(false);
            }
            if !status.success() {
                return Err(format!("{}: export stopped ({status})", job.source.display()));
            }
            break;
        }
        let stop = cancelled.load(Ordering::Acquire);
        if stop || started.elapsed() > limit {
            let _ = child.kill();
            let _ = child.wait();
            if stop { return Err("Export cancelled".into()); }
            return Err(format!("Worker exceeded its {} s deadline", limit.as_secs()));
        }
        thread::sleep(Duration::from_millis(15));
    }
    input.join().map_err(|_| "Input pipe interrupted")?
        .map_err(|e| format!("Cannot transfer source: {e}"))?;
    if cancelled.load(Ordering::Acquire) {
        return Err("Export cancelled".into());
    }
    Ok(true)
}

// The offline harness provisions the same stable lock used by Swift.
// The CLI owns this guard through final publication. MCP exec closes it,
// then ProtocolServer checks the generation again before opening a project.
#[cfg(any(feature = "update-lab", feature = "updates"))]
fn admit_work() -> Result<fs::File, String> {
    use std::os::unix::fs::OpenOptionsExt;
    let executable = env::current_exe().map_err(|e| e.to_string())?;
    #[cfg(feature = "updates")]
    let root = env::home_dir().ok_or("Missing user home")?
        .join("Library/Application Support/com.ivvideo.ivgobo/Updates");
    #[cfg(not(feature = "updates"))]
    let base = executable.ancestors().nth(5);
    #[cfg(not(feature = "updates"))]
    let root = match base {
        Some(dir) if executable.ends_with("host/IVGobo.app/Contents/Helpers/ivgobo") =>
            dir.join("Application Support/IVGobo/Updates"),
        _ => PathBuf::from(env::var_os("IVGOBO_UPDATE_LAB_ROOT").ok_or("Missing update state")?),
    };
    if !root.is_absolute() { return Err("Invalid update path".into()); }
    let lock = fs::OpenOptions::new().read(true).custom_flags(0x100 | 0x4) // Darwin O_NOFOLLOW | O_NONBLOCK
        .open(root.join("gate")).map_err(|e| e.to_string())?;
    let meta = lock.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.nlink() != 1 { return Err("Invalid update lock".into()); }
    lock.try_lock_shared().map_err(|_| "An update is in progress. Retry after it finishes.")?;
    let resources = executable.ancestors().nth(2).ok_or("Missing resources")?.join("Resources");
    let build = fs::read_to_string(resources.join("BuildID.txt")).map_err(|e| e.to_string())?;
    let generation = fs::read_to_string(root.join("generation")).map_err(|e| e.to_string())?;
    if build.trim().len() != 36 || build.trim() != generation.trim() {
        return Err("IVGobo was updated. Reconnect this client.".into());
    }
    Ok(lock)
}

fn run() -> Result<(), String> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    if args.len() == 1 && args[0] == "info" {
        println!("IVGobo {} / {}-{}", env!("CARGO_PKG_VERSION"), env::consts::OS, env::consts::ARCH);
        let status = worker()?.arg("info").status().map_err(|e| e.to_string())?;
        return if status.success() { Ok(()) } else { Err("Runtime probe failed".into()) };
    }
    if args.is_empty() || args == ["--help"] {
        println!("{USAGE}");
        return Ok(());
    }
    #[cfg(any(feature = "update-lab", feature = "updates"))]
    let _work = admit_work()?;
    if args[0] == "mcp" {
        let target = match args.as_slice() {
            [_] => env::current_dir().map_err(|e| e.to_string())?,
            [_, path] => PathBuf::from(path),
            _ => return Err(USAGE.into()),
        };
        let target = target.as_path();
        if !target.is_absolute() {
            return Err("Choose an absolute project path".into());
        }
        let mut child = worker()?;
        child.args(["mcp", env!("CARGO_PKG_VERSION")])
            .arg(env::current_exe().map_err(|e| e.to_string())?);
        let folder = if target.is_dir() {
            target
        } else if !target.is_symlink() && target.is_file()
            && target.extension().is_some_and(|e| e.eq_ignore_ascii_case("ivgobo")) {
            child.arg(target.file_name().ok_or("Missing project name")?);
            target.parent().ok_or("Missing project directory")?
        } else {
            return Err("Choose an existing project directory or .ivgobo file".into());
        };
        let folder = folder.canonicalize().map_err(|e| e.to_string())?;
        if folder.parent().is_none() { return Err("Cannot use the filesystem root".into()); }
        let home = env::var_os("HOME").and_then(|h| fs::canonicalize(h).ok());
        if home.as_ref() == Some(&folder)
            || ["/Users", "/Applications", "/System", "/Library", "/private", "/private/tmp", "/Volumes"]
                .iter().any(|root| folder == Path::new(root))
            || folder.components().any(|c| Path::new(c.as_os_str()).extension().is_some_and(|s| s.eq_ignore_ascii_case("app"))) {
            return Err("Start IVGobo MCP in a task folder or supply its absolute path.".into());
        }
        let error = child.current_dir(folder).exec();
        return Err(format!("Cannot launch macOS stdio adapter: {error}"));
    }
    if args[0] == "--project" {
        return project::run(&args[1..]);
    }
    let supervised = args[0] == "--supervised";
    let job = Job::parse(if supervised { &args[1..] } else { &args })?;
    let html = job.read_source()?;
    render(job, html, supervised, false)
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("IVGobo: {message}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn disk_publication() {
        let root = env::current_dir().unwrap().join(format!(".disk-test-{}", std::process::id()));
        fs::create_dir(&root).unwrap();
        let output = root.join("scene.png");
        let layer = root.join("scene-alpha.png");
        {
            let stage = Stage::with_suffixes(&output, Some("-alpha,-alpha"), false).unwrap();
            assert!(stage.probe(&output).is_err());
        }
        {
            let mut stage = Stage::with_suffixes(&output, Some("-alpha"), false).unwrap();
            stage.probe(&output).unwrap();
            assert_eq!(fs::read_dir(&stage.dir).unwrap().count(), 0);
            fs::write(&stage.file, b"main").unwrap();
            fs::write(&stage.extras[0], b"alpha").unwrap();
            // A concurrent writer takes the primary name after preflight.
            fs::write(&output, b"other").unwrap();
            assert!(stage.publish(&output).is_err());
            assert_eq!(fs::read(&output).unwrap(), b"other");
            assert!(!layer.exists());
            assert_eq!(fs::read(&stage.extras[0]).unwrap(), b"alpha");
            fs::remove_file(&output).unwrap();
            stage.publish(&output).unwrap();
            assert_eq!(fs::read(&output).unwrap(), b"main");
            assert_eq!(fs::read(&layer).unwrap(), b"alpha");
        }
        fs::remove_file(output).unwrap();
        fs::remove_file(layer).unwrap();
        fs::remove_dir(root).unwrap();
    }
}
