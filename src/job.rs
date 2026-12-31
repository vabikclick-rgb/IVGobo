use std::ffi::OsString;
use std::fs;
use std::path::PathBuf;

pub const USAGE: &str = "ivgobo info
ivgobo mcp [absolute-workspace-or-file.ivgobo]
ivgobo render <source.html|source.svg> <output.mp4|output.mov|output.webp> <width> <height> <fps> <frame-count> [--start-frame <zero-based-index>] [--format h264|hevc10|prores422|prores422hq|prores4444|dxv3|webp] [--mbps <average-Mbit/s>]
ivgobo frame  <source.html|source.svg> <output.png> <width> <height> <fps> <frame-index>";

#[derive(Debug, PartialEq)]
pub enum Output {
    Movie,
    Still,
}

#[derive(Debug)]
pub struct Job {
    pub bitrate: Option<u32>,
    pub format: &'static str,
    pub source: PathBuf,
    pub destination: PathBuf,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub frames: u32,
    pub start_frame: u32,
    pub output: Output,
}

fn number(raw: &OsString, name: &str) -> Result<u32, String> {
    raw.to_str().and_then(|s| s.parse().ok())
        .ok_or_else(|| format!("Invalid {name} (expected an unsigned integer)"))
}

impl Job {
    pub fn parse(args: &[OsString]) -> Result<Self, String> {
        let mut format = None;
        let mut start = None;
        let mut bitrate = None;
        for pair in args.get(7..).unwrap_or_default().chunks(2) {
            let [flag, value] = pair else { return Err(USAGE.into()); };
            if flag == "--start-frame" && start.is_none() {
                start = Some(number(value, "start frame")?);
            } else if flag == "--mbps" && bitrate.is_none() {
                let bps = value.to_str().and_then(|s| s.parse::<f64>().ok())
                    .map(|n| n * 1_000_000.0)
                    .filter(|n| (1.0..=f64::from(i32::MAX)).contains(n))
                    .ok_or("Expected a positive H.264 or HEVC rate up to 2147.483647 Mbps")?;
                bitrate = Some(bps.round() as u32);
            } else if flag == "--format" && format.is_none() {
                format = Some(match value.to_str() {
                    Some("h264") => "h264",
                    Some("hevc10") => "hevc10",
                    Some("prores422") => "prores422",
                    Some("prores422hq") => "prores422hq",
                    Some("prores4444") => "prores4444",
                    Some("dxv3") => "dxv3",
                    Some("webp") => "webp",
                    _ => return Err("Expected --format h264, hevc10, prores422, prores422hq, prores4444, dxv3 or webp".into()),
                });
            } else {
                return Err("Unknown or duplicate export option".into());
            }
        }
        let [mode, source, destination, w, h, rate, last, ..] = args else {
            return Err(USAGE.into());
        };
        let (output, extension) = match mode.to_str() {
            Some("render") if format == Some("webp") => (Output::Movie, "webp"),
            Some("render") => (Output::Movie, if matches!(format, Some("dxv3" | "prores422" | "prores422hq" | "prores4444")) { "mov" } else { "mp4" }),
            Some("frame") if format.is_some() => return Err("--format applies to movies only".into()),
            Some("frame") if start.is_some() => return Err("--start-frame applies to movies only".into()),
            Some("frame") => (Output::Still, "png"),
            _ => return Err(USAGE.into()),
        };
        if bitrate.is_some() && extension != "mp4" {
            return Err("--mbps requires H.264 or HEVC video".into());
        }
        let destination = PathBuf::from(destination);
        if !destination.extension().and_then(|x| x.to_str())
            .is_some_and(|ext| ext.eq_ignore_ascii_case(extension)) {
            if output == Output::Movie && format.is_none() {
                return Err("Expected .mp4 or choose --format prores4444 or --format dxv3 for .mov, or --format webp for .webp".into());
            }
            return Err(format!("Expected .{extension} destination"));
        }
        let width = number(w, "width")?;
        let height = number(h, "height")?;
        let fps = number(rate, "fps")?;
        let value = number(last, "frame count or index")?;
        if !(1..=240).contains(&fps) {
            return Err("This prototype supports integer rates from 1 to 240 fps".into());
        }
        if width == 0 || height == 0 || width > 8192 || height > 8192
            || u64::from(width) * u64::from(height) > 16_777_216 {
            return Err("Canvas exceeds this worker's size limits or is empty".into());
        }
        if output == Output::Movie && (width % 2 != 0 || height % 2 != 0) {
            return Err("Video output needs even dimensions".into());
        }
        if format == Some("dxv3") && width % 16 != 0 {
            return Err("DXV3 needs a width divisible by 16 for compatible playback".into());
        }
        // Sequential replay preserves effects and simulations with accumulated state.
        let frames = match output {
            Output::Movie => value,
            Output::Still => value.checked_add(1).ok_or("Frame index overflow")?,
        };
        if frames == 0 || frames > 1_000_000 {
            return Err("Expected 1 to 1000000 frames in this worker".into());
        }
        let start_frame = start.unwrap_or(0);
        if start_frame > 1_000_000 - frames {
            return Err("Start frame plus frame count must not exceed 1000000".into());
        }
        Ok(Self { bitrate, format: format.unwrap_or("h264"), source: source.into(), destination, width, height, fps, frames, start_frame, output })
    }

    pub fn read_source(&self) -> Result<String, String> {
        if self.destination.symlink_metadata().is_ok() {
            return Err(format!("Destination already exists: {}", self.destination.display()));
        }
        let file = &self.source;
        if !file.is_file() {
            return Err(format!("Expected a local HTML or SVG file: {}", file.display()));
        }
        let html = fs::read_to_string(file).map_err(|e| format!("{}: {e}", file.display()))?;
        if html.trim().is_empty() {
            return Err("Empty source".into());
        }
        Ok(html)
    }
}
