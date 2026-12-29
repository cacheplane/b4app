//! Shared with the B4 CLI's b4-project-tree-v1. Validate metadata before
//! telling a client which bytes are missing. Never return user input in errors.
use std::collections::BTreeMap;
use std::sync::LazyLock;

use b4hub::error::ApiError;
use base64::{engine::general_purpose::STANDARD, Engine as _};
use regex::Regex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct File {
    path: String,
    sha256: String,
    size: u32,
    executable: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Request {
    pub request_id: Uuid,
    pub base_generation: i64,
    #[serde(default)]
    pub writer_generation: i64,
    pub tree_sha256: String,
    pub preview: bool,
    pub files: Vec<File>,
    pub blobs: Option<BTreeMap<String, String>>,
}

fn invalid() -> ApiError {
    ApiError::invalid_request("invalid project manifest or source content")
}

fn path_allowed(path: &str) -> bool {
    static PORTABLE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^[a-zA-Z0-9._ /\[\]()-]{1,1024}$").unwrap());
    static DENIED: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(r"(?i)^(?:con|prn|aux|nul|com[1-9]|lpt[1-9]|",
              r"node_modules|workspace|dist|build|coverage|logs?|cache|credentials?|secrets?|keys?)(?:\.|$)|",
              r"^(?:(?:package|package-lock|npm-shrinkwrap)\.json|bun\.lockb?|yarn\.lock|pnpm-lock\.yaml|deno\.lock)$")).unwrap()
    });
    static SOURCE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^(?:src|test|tests)/.+\.(?:[cm]?[jt]s|[jt]sx|json|txt|md)$").unwrap()
    });
    if matches!(
        path,
        "package.json" | "package-lock.json" | "b4.config.ts" | "tsconfig.json" | "AGENTS.md"
    ) {
        return true;
    }
    PORTABLE.is_match(path)
        && SOURCE.is_match(path)
        && path.split('/').all(|part| {
            !part.is_empty()
                && part.len() <= 255
                && !part.starts_with(['.', ' '])
                && !part.ends_with(['.', ' '])
                && !part.contains("  ")
                && !DENIED.is_match(part)
        })
}

pub(crate) fn tree(files: &[File]) -> String {
    let mut hash = Sha256::new();
    hash.update(b"b4-project-tree-v1\n");
    for file in files {
        hash.update(format!(
            "{}\t{}\t{}\t0\n",
            file.path, file.sha256, file.size
        ));
    }
    format!("{:x}", hash.finalize())
}

impl File {
    /// Recheck stored manifests by the same rules used to admit a new save.
    pub fn inventory(files: &mut [Self], digest: &str) -> Result<BTreeMap<String, u32>, ApiError> {
        if files.len() > 1000 {
            return Err(invalid());
        }
        files.sort_unstable_by(|a, b| a.path.cmp(&b.path));
        let mut sizes = BTreeMap::new();
        let mut keys = Vec::new();
        let mut total = 0;
        for file in files.iter() {
            if file.executable
                || !path_allowed(&file.path)
                || file.size > 2 * 1024 * 1024
                || file.sha256.len() != 64
                || !file
                    .sha256
                    .bytes()
                    .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
                || sizes
                    .insert(file.sha256.clone(), file.size)
                    .is_some_and(|old| old != file.size)
            {
                return Err(invalid());
            }
            total += file.size;
            if total > 8 * 1024 * 1024 {
                return Err(invalid());
            }
            // Sort by folded segments. Adjacent comparisons suffice for every
            // shared prefix without allocating a key per possible directory.
            keys.push((
                file.path.to_ascii_lowercase().replace('/', "\0"),
                &file.path,
            ));
        }
        keys.sort_unstable();
        for pair in keys.windows(2) {
            let left = pair[0].1;
            let right = pair[1].1;
            if left == right
                || right
                    .strip_prefix(left)
                    .is_some_and(|tail| tail.starts_with('/'))
            {
                return Err(invalid());
            }
            for (a, b) in left.split('/').zip(right.split('/')) {
                if !a.eq_ignore_ascii_case(b) {
                    break;
                }
                if a != b {
                    return Err(invalid());
                }
            }
        }
        if ["b4.config.ts", "package.json", "package-lock.json"]
            .iter()
            .any(|path| !files.iter().any(|file| file.path == *path))
            || tree(files) != digest
        {
            return Err(invalid());
        }
        Ok(sizes)
    }
}

impl Request {
    pub fn validate(&mut self) -> Result<(), ApiError> {
        if self.base_generation < 0 || self.writer_generation < 0 {
            return Err(invalid());
        }
        File::inventory(&mut self.files, &self.tree_sha256).map(|_| ())
    }

    pub fn missing(&self, previous: &[File]) -> Result<BTreeMap<String, u32>, ApiError> {
        let have: BTreeMap<_, _> = previous.iter().map(|f| (&f.sha256, f.size)).collect();
        let mut need = BTreeMap::new();
        for file in &self.files {
            match have.get(&file.sha256) {
                Some(size) if *size != file.size => return Err(invalid()),
                Some(_) => (),
                None => {
                    need.insert(file.sha256.clone(), file.size);
                }
            }
        }
        Ok(need)
    }

    // A replay may contain its original bytes or no bytes after a new plan.
    // Validate any supplied content even if the receipt is already durable.
    pub fn validate_replay(&mut self) -> Result<(), ApiError> {
        let sent = self.blobs.as_ref().ok_or_else(invalid)?;
        let sizes = self
            .files
            .iter()
            .filter(|f| sent.contains_key(&f.sha256))
            .map(|f| (f.sha256.clone(), f.size))
            .collect();
        self.decode(&sizes)?;
        Ok(())
    }

    pub fn decode(
        &mut self,
        missing: &BTreeMap<String, u32>,
    ) -> Result<Vec<(String, Vec<u8>)>, ApiError> {
        let blobs = self.blobs.take().ok_or_else(invalid)?;
        if blobs.len() != missing.len() {
            return Err(invalid());
        }
        blobs
            .into_iter()
            .map(|(sha, encoded)| {
                let size = *missing.get(&sha).ok_or_else(invalid)? as usize;
                if encoded.len() != size.div_ceil(3) * 4 {
                    return Err(invalid());
                }
                let bytes = STANDARD.decode(encoded).map_err(|_| invalid())?;
                if !valid_content(&bytes, size, &sha) {
                    return Err(invalid());
                }
                Ok((sha, bytes))
            })
            .collect()
    }
}

pub(crate) fn valid_content(bytes: &[u8], size: usize, sha: &str) -> bool {
    bytes.len() == size && format!("{:x}", Sha256::digest(bytes)) == sha && source_allowed(bytes)
}

// A second guard against common accidental inclusions. The Mac checks before
// transmission and the isolated builder still has to run its own package checks.
fn source_allowed(bytes: &[u8]) -> bool {
    static SECRET: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(r#"(?i:-----BEGIN [A-Z ]*PRIVATE KEY-----|_authToken\b|://[^\s/@]+@|"#,
              r#"(?:api[_-]?key|access[_-]?token|password|client[_-]?secret)["']?\s*[:=]\s*["'][^"']+["'])|"#,
              r#"\b(?:sk-|lsv2_|gh[pousr]_|github_pat_|npm_|AKIA)[A-Za-z0-9_-]{16,}"#)).unwrap()
    });
    std::str::from_utf8(bytes).is_ok_and(|text| !text.contains('\0') && !SECRET.is_match(text))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn manifest(extra: &[&str]) -> Request {
        let mut files: Vec<File> = ["package.json", "package-lock.json", "b4.config.ts"]
            .into_iter()
            .chain(extra.iter().copied())
            .map(|path| File {
                path: path.into(),
                size: 0,
                sha256: format!("{:x}", Sha256::digest([])),
                executable: false,
            })
            .collect();
        files.sort_by(|a, b| a.path.cmp(&b.path));
        Request {
            request_id: Uuid::new_v4(),
            base_generation: 0,
            writer_generation: 0,
            tree_sha256: tree(&files),
            preview: false,
            files,
            blobs: None,
        }
    }

    #[test]
    fn file_and_directory_collisions_fail_even_with_a_matching_digest() {
        for paths in [
            ["src/A/index.ts", "src/a/other.ts"],
            ["src/a/index.ts", "src/a/Index.ts"],
            ["src/a/index.ts", "src/a/index.ts"],
            ["src/a.ts", "src/a.ts/other.ts"],
        ] {
            assert!(manifest(&paths).validate().is_err());
        }
        let mut valid = manifest(&["src/A/index.ts", "src/A/other.ts", "src/a.ts"]);
        valid.files.reverse();
        assert!(valid.validate().is_ok());
    }

    #[test]
    fn paths_stay_inside_the_capture_set() {
        for path in [
            "src/app/[owner]/index.ts",
            "src/(team)/a.mjs",
            "tests/valid.test.ts",
            "AGENTS.md",
        ] {
            assert!(path_allowed(path), "{path}");
        }
        for path in [
            "src/../a.ts",
            "src//a.ts",
            "src/a./b.ts",
            "src/con/x.ts",
            "src/a  b/c.ts",
            "src/.env.ts",
            "src/node_modules/x.ts",
            "src/a/package.json",
            "src/workspace/log.md",
            "src/secrets.json",
            "workspace/doc.md",
            "src/key.txt",
            "src/a.TS",
            "src/a/ö.ts",
            "/src/main.ts",
        ] {
            assert!(!path_allowed(path), "{path}");
        }
        for value in [
            "\0",
            "https://bearer@host",
            "sk-aaaaaaaaaaaaaaaaaaa",
            "client_secret = 'value'",
            "-----BEGIN PRIVATE KEY-----",
        ] {
            assert!(!source_allowed(value.as_bytes()));
        }
        assert!(source_allowed(b"const key = process.env.OPENAI_API_KEY"));
    }
}
