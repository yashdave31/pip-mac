//! usage: pip-tinyasr model.tzf silero_vad.onnx lang audio.f32 out.json
//! audio.f32 is raw 16 kHz mono f32 (little endian). Prints "p 0.42" progress lines.
use std::io::{Read, Write};

fn json_str(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '"' | '\\' => { o.push('\\'); o.push(c) }
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

fn run(a: &[String]) -> Result<(), String> {
    let mut m = tinyasr::Models::load_file(&a[1], &a[2]).map_err(|e| e.to_string())?;
    m.set_threads(std::thread::available_parallelism().map_or(4, |n| n.get().min(4)));
    let mut audio = std::fs::File::open(&a[4]).map_err(|e| e.to_string())?;
    let total = audio.metadata().map_err(|e| e.to_string())?.len().max(1);
    let mut f = tinyasr::Transcription::new(&m, &a[3], tinyasr::DEFAULT_BEAM)?;
    let mut words = Vec::new();
    let mut drain = |f: &mut tinyasr::Transcription| {
        while let Some(piece) = f.next() {
            for w in piece {
                if !w.text.trim().is_empty() {
                    words.push(format!("{{\"w\":{},\"s\":{:.2},\"e\":{:.2}}}", json_str(w.text.trim()), w.start, w.end));
                }
            }
        }
    };
    // 10 s at a time, so an hour-long call never sits in memory
    let (mut buf, mut read) = (vec![0u8; 640_000], 0u64);
    loop {
        let mut n = 0;
        while n < buf.len() {
            let k = audio.read(&mut buf[n..]).map_err(|e| e.to_string())?;
            if k == 0 { break }
            n += k;
        }
        if n == 0 { break }
        let pcm: Vec<f32> = buf[..n].chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
        f.push(&pcm);
        drain(&mut f);
        read += n as u64;
        println!("p {:.3}", read as f64 / total as f64);
        std::io::stdout().flush().ok();
    }
    f.finish();
    drain(&mut f);
    std::fs::write(&a[5], format!("[{}]", words.join(","))).map_err(|e| e.to_string())
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a.len() != 6 {
        eprintln!("usage: pip-tinyasr model.tzf vad.onnx lang audio.f32 out.json");
        std::process::exit(2);
    }
    if let Err(e) = run(&a) {
        eprintln!("tinyasr: {e}");
        std::process::exit(1);
    }
}
