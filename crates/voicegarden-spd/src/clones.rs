//! User-created cloned voices: a zero-shot model (pocket, zipvoice) plus
//! a reference clip — the Linux sibling of VoiceGarden-AVSynth's
//! Cloning view.
//!
//! Clones live in `~/.config/voicegarden-spd/clones.json` and are built
//! by the `voicegarden-spd clone` CLI; the module reads the store at
//! startup and merges the clones into the voice list like any local
//! model (`clone-<name>#0`). No network, no model copies: the clone
//! references an already-installed model directory and the reference
//! audio by absolute path.
//!
//! Reference requirements per family (rust-tts-wrapper):
//! * pocket — `referenceAudio` only (English)
//! * zipvoice — `referenceAudio` **and** its exact `referenceText`

use std::path::{Path, PathBuf};

use crate::config::ModuleConfig;
use crate::voices::VgVoice;

/// One saved clone.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct CloneVoice {
    /// Short user name (`alice`) — becomes the voice `clone-alice#0`.
    pub name: String,
    /// Registry id of the zero-shot model this clone uses
    /// (e.g. `kyutai-en-pocket-tts-int8`).
    pub model_id: String,
    /// Absolute path to the reference clip (16-bit PCM wav).
    pub reference_audio: PathBuf,
    /// Exact transcript of the reference clip — required by zipvoice,
    /// ignored by pocket.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reference_text: Option<String>,
    /// BCP-47 language the clone speaks (used for voice matching).
    pub language: String,
}

/// Where the store lives (`~/.config/voicegarden-spd/clones.json`).
#[must_use]
pub fn clones_file(cfg: &ModuleConfig) -> PathBuf {
    cfg.credentials_file
        .parent()
        .map_or_else(|| PathBuf::from("clones.json"), |d| d.join("clones.json"))
}

/// Load the store (missing/corrupt file → empty — the module must always
/// start).
#[must_use]
pub fn load_clones(path: &Path) -> Vec<CloneVoice> {
    #[derive(serde::Deserialize)]
    struct Store {
        #[serde(default)]
        clones: Vec<CloneVoice>,
    }
    std::fs::read_to_string(path)
        .ok()
        .and_then(|text| serde_json::from_str::<Store>(&text).ok())
        .map_or_else(Vec::new, |s| s.clones)
}

/// Persist the store (pretty-printed; parent dirs created).
///
/// # Errors
/// IO/serialisation failure, with the path in the message.
pub fn save_clones(path: &Path, clones: &[CloneVoice]) -> Result<(), String> {
    let text = serde_json::to_string_pretty(&serde_json::json!({ "clones": clones }))
        .map_err(|e| e.to_string())?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
    }
    std::fs::write(path, text + "\n").map_err(|e| format!("{}: {e}", path.display()))
}

/// Validate a clone before saving: unique sane name, reference clip
/// exists, model known and installed, and the family's transcript rule.
///
/// # Errors
/// A human-readable reason list (one per problem).
pub fn validate_clone(
    clone: &CloneVoice,
    existing: &[CloneVoice],
    cfg: &ModuleConfig,
) -> Result<(), Vec<String>> {
    let mut problems = Vec::new();
    let name = clone.name.to_ascii_lowercase();
    if name.is_empty() || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
        problems.push(format!(
            "name {:?} invalid — use lowercase letters, digits and dashes",
            clone.name
        ));
    }
    if existing.iter().any(|c| c.name.to_ascii_lowercase() == name) {
        problems.push(format!("clone {:?} already exists", clone.name));
    }
    if !clone.reference_audio.is_file() {
        problems.push(format!(
            "reference clip {} not found",
            clone.reference_audio.display()
        ));
    }
    let Some(info) = sherpa_onnx_models::models().get(&clone.model_id) else {
        problems.push(format!(
            "model {} is not in the registry — see `voicegarden-spd model find`",
            clone.model_id
        ));
        return Err(problems);
    };
    let model_type = info.model_type.as_str();
    if !matches!(model_type, "pocket" | "zipvoice") {
        problems.push(format!(
            "model {} is a {model_type} model — cloning needs a zero-shot model \
             (pocket or zipvoice; try `model find pocket`)",
            clone.model_id
        ));
    }
    if model_type == "zipvoice" && clone.reference_text.as_deref().unwrap_or("").is_empty() {
        problems.push(format!(
            "model {} requires the reference clip's exact transcript (--text)",
            clone.model_id
        ));
    }
    // The model must be findable in one of the configured model dirs —
    // clone voices embed the dir they resolve from.
    if find_model_dir(cfg, &clone.model_id).is_none() {
        problems.push(format!(
            "model {} is not installed — install it first (`voicegarden-spd model install {}`)",
            clone.model_id, clone.model_id
        ));
    }
    if problems.is_empty() {
        Ok(())
    } else {
        Err(problems)
    }
}

/// The models-root directory that holds `model_id`, from the configured
/// scan dirs.
#[must_use]
pub fn find_model_dir(cfg: &ModuleConfig, model_id: &str) -> Option<PathBuf> {
    cfg.models_dirs()
        .into_iter()
        .find(|d| d.join(model_id).is_dir())
}

/// Build the speech-dispatcher voices for the saved clones (skipping
/// clones whose model or reference clip has vanished — the module must
/// still start).
#[must_use]
pub fn clone_voices(cfg: &ModuleConfig) -> Vec<VgVoice> {
    let registry = sherpa_onnx_models::models();
    let clones = load_clones(&clones_file(cfg));
    let mut voices = Vec::new();
    for clone in clones {
        let Some(dir) = find_model_dir(cfg, &clone.model_id) else {
            eprintln!(
                "voicegarden-spd: clone {}: model {} not installed — skipped",
                clone.name, clone.model_id
            );
            continue;
        };
        if !clone.reference_audio.is_file() {
            eprintln!(
                "voicegarden-spd: clone {}: reference clip {} missing — skipped",
                clone.name,
                clone.reference_audio.display()
            );
            continue;
        }
        let info = registry.get(&clone.model_id);
        let sample_rate = info.map_or(24_000, |i| i.sample_rate);
        let model_type = info.map_or_else(String::new, |i| i.model_type.clone());
        let display = info.map_or_else(|| clone.model_id.clone(), |i| i.name.clone());
        let mut creds = serde_json::json!({
            "modelPath": dir.to_string_lossy(),
            "modelId": clone.model_id,
            "numThreads": cfg.num_threads.to_string(),
            "referenceAudio": clone.reference_audio.to_string_lossy(),
            "lexiconCompat": "true",
        });
        if let Some(text) = &clone.reference_text {
            creds["referenceText"] = serde_json::Value::String(text.clone());
        }
        voices.push(VgVoice {
            spd_name: format!("clone-{}#0", clone.name.to_ascii_lowercase()),
            language: clone.language.clone(),
            variant: String::new(),
            engine_id: "sherpaonnx".into(),
            engine_voice_id: clone.model_id.clone(),
            credentials: creds.to_string(),
            fallback: None,
            sample_rate: Some(sample_rate),
            pcm_rate: sample_rate,
            ssml_capable: false,
            display_name: format!("{} (cloned)", display),
            gender: "Unknown".into(),
            quality: String::new(),
            model_type,
            languages: vec![clone.language.clone()],
            multilingual: false,
            license: info.map_or_else(String::new, |i| i.license.clone()),
            num_speakers: 1,
        });
    }
    voices
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp_cfg() -> (ModuleConfig, tempfile::TempDir) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = ModuleConfig::default();
        (
            ModuleConfig {
                credentials_file: dir.path().join("clones.json"),
                ..cfg
            },
            dir,
        )
    }

    #[test]
    fn store_roundtrip_and_missing_file() {
        let (cfg, dir) = tmp_cfg();
        assert!(load_clones(&clones_file(&cfg)).is_empty());
        let clone = CloneVoice {
            name: "alice".into(),
            model_id: "kyutai-en-pocket-tts-int8".into(),
            reference_audio: dir.path().join("ref.wav"),
            reference_text: None,
            language: "en".into(),
        };
        save_clones(&clones_file(&cfg), std::slice::from_ref(&clone)).unwrap();
        assert_eq!(load_clones(&clones_file(&cfg)), vec![clone]);
    }

    #[test]
    fn corrupt_store_is_empty() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("clones.json"), "{not json").unwrap();
        assert!(load_clones(&dir.path().join("clones.json")).is_empty());
    }

    #[test]
    fn validate_rejects_bad_clones() {
        let dir = tempfile::tempdir().unwrap();
        // Hermetic: an isolated config whose model dirs are empty, so
        // "not installed" is deterministic.
        let cfg = ModuleConfig {
            models_dir: dir.path().join("models"),
            legacy_models_dirs: vec![],
            credentials_file: dir.path().join("clones.json"),
            ..ModuleConfig::default()
        };
        // pocket model, reference missing
        let clone = CloneVoice {
            name: "Bad Name!".into(),
            model_id: "kyutai-en-pocket-tts-int8".into(),
            reference_audio: PathBuf::from("/nonexistent/ref.wav"),
            reference_text: None,
            language: "en".into(),
        };
        let errs = validate_clone(&clone, &[], &cfg).unwrap_err();
        assert!(errs.iter().any(|e| e.contains("name")));
        assert!(errs.iter().any(|e| e.contains("reference clip")));
        // model known but not installed — separate problem
        assert!(errs.iter().any(|e| e.contains("not installed")));
    }

    #[test]
    fn validate_requires_transcript_for_zipvoice() {
        let (_cfg, dir) = tmp_cfg();
        // pretend the model is installed
        std::fs::create_dir_all(dir.path().join(
            ".local/share/voicegarden/sherpa-onnx-models/zipvoice-zh_en-emilia-distill-int8",
        ))
        .unwrap();
        let cfg = ModuleConfig {
            models_dir: dir
                .path()
                .join(".local/share/voicegarden/sherpa-onnx-models"),
            legacy_models_dirs: vec![],
            credentials_file: dir.path().join("clones.json"),
            ..ModuleConfig::default()
        };
        let ref_wav = dir.path().join("ref.wav");
        std::fs::write(&ref_wav, b"wav").unwrap();
        let clone = CloneVoice {
            name: "alice".into(),
            model_id: "zipvoice-zh_en-emilia-distill-int8".into(),
            reference_audio: ref_wav,
            reference_text: None,
            language: "en".into(),
        };
        let errs = validate_clone(&clone, &[], &cfg).unwrap_err();
        assert!(errs.iter().any(|e| e.contains("transcript")), "{errs:?}");
    }
}
