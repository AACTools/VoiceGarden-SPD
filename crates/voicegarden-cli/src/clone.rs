//! `voicegarden-spd clone` — create, list, test and remove cloned
//! voices (a zero-shot pocket/zipvoice model + a reference clip).
//! The Linux counterpart of VoiceGarden-AVSynth's Cloning view.

use std::process::ExitCode;

use clap::Subcommand;
use voicegarden_spd::clones::{self, CloneVoice};
use voicegarden_spd::config::ModuleConfig;

#[derive(Subcommand)]
pub enum CloneCmd {
    /// Save a cloned voice from a reference clip (appears as clone-<name>#0)
    Create {
        /// Short name for the clone (lowercase letters, digits, dashes)
        name: String,
        /// Zero-shot model to clone through — pocket (English, no
        /// transcript needed) or zipvoice (transcript required)
        #[arg(long)]
        model: String,
        /// Reference clip: 16-bit PCM wav of the voice to clone
        #[arg(long)]
        reference: String,
        /// Exact transcript of the reference clip (required for
        /// zipvoice, ignored by pocket)
        #[arg(long)]
        text: Option<String>,
        /// Language the clone speaks (default: en)
        #[arg(long, default_value = "en")]
        lang: String,
    },
    /// Show saved clones
    List,
    /// Synthesise through a clone (no speechd)
    Test {
        name: String,
        #[arg(default_value = "Hello from your cloned voice.")]
        text: String,
    },
    /// Remove a saved clone
    Remove { name: String },
}

pub fn run(cmd: CloneCmd, cfg: &ModuleConfig) -> ExitCode {
    match cmd {
        CloneCmd::Create {
            name,
            model,
            reference,
            text,
            lang,
        } => create(&name, &model, &reference, text, &lang, cfg),
        CloneCmd::List => list(cfg),
        CloneCmd::Test { name, text } => test(&name, &text, cfg),
        CloneCmd::Remove { name } => remove(&name, cfg),
    }
}

fn create(
    name: &str,
    model: &str,
    reference: &str,
    text: Option<String>,
    lang: &str,
    cfg: &ModuleConfig,
) -> ExitCode {
    let path = clones::clones_file(cfg);
    let existing = clones::load_clones(&path);
    let clone = CloneVoice {
        name: name.to_ascii_lowercase(),
        model_id: model.to_string(),
        reference_audio: std::fs::canonicalize(reference).unwrap_or_else(|_| reference.into()),
        reference_text: text,
        language: lang.to_string(),
    };
    if let Err(problems) = clones::validate_clone(&clone, &existing, cfg) {
        for p in problems {
            eprintln!("voicegarden-spd: {p}");
        }
        return ExitCode::FAILURE;
    }
    let mut all = existing;
    all.push(clone);
    if let Err(e) = clones::save_clones(&path, &all) {
        eprintln!("voicegarden-spd: {e}");
        return ExitCode::FAILURE;
    }
    println!("saved clone {}", name.to_ascii_lowercase());
    println!(
        "select it with:  spd-say -o voicegarden-spd -y clone-{}#0",
        name.to_ascii_lowercase()
    );
    println!("hear it now:     voicegarden-spd clone test {}", name);
    ExitCode::SUCCESS
}

fn list(cfg: &ModuleConfig) -> ExitCode {
    let clones = clones::load_clones(&clones::clones_file(cfg));
    if clones.is_empty() {
        println!("no clones saved — create one with `voicegarden-spd clone create`");
        return ExitCode::SUCCESS;
    }
    println!("{:<12} {:<28} {:<6} REFERENCE", "NAME", "MODEL", "LANG");
    for c in &clones {
        println!(
            "{:<12} {:<28} {:<6} {}",
            c.name,
            c.model_id,
            c.language,
            c.reference_audio.display()
        );
        if let Some(t) = &c.reference_text {
            let preview: String = t.chars().take(60).collect();
            println!(
                "             transcript: {preview}{}",
                if t.chars().count() > 60 { "…" } else { "" }
            );
        }
    }
    ExitCode::SUCCESS
}

fn test(name: &str, text: &str, _cfg: &ModuleConfig) -> ExitCode {
    let voice = format!("clone-{}#0", name.to_ascii_lowercase());
    match crate::voice::preview(&voice, text, None) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("voicegarden-spd: {e}");
            ExitCode::FAILURE
        }
    }
}

fn remove(name: &str, cfg: &ModuleConfig) -> ExitCode {
    let path = clones::clones_file(cfg);
    let lower = name.to_ascii_lowercase();
    let existing = clones::load_clones(&path);
    let remaining: Vec<CloneVoice> = existing
        .iter()
        .filter(|c| c.name != lower)
        .cloned()
        .collect();
    if remaining.len() == existing.len() {
        eprintln!("voicegarden-spd: no clone named {name:?}");
        return ExitCode::FAILURE;
    }
    if let Err(e) = clones::save_clones(&path, &remaining) {
        eprintln!("voicegarden-spd: {e}");
        return ExitCode::FAILURE;
    }
    println!("removed clone {name}");
    ExitCode::SUCCESS
}
