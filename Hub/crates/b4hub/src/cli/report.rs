//! What an operator command prints: text for a person, or with `--json` one document for a script.

use serde_json::Value;

/// A command's result in both forms. JSON keys are camelCase. A list is an object with one array,
/// a single subject is one object, and a change has a `changed` flag.
#[derive(Debug)]
pub struct Report {
    pub text: String,
    pub json: Value,
}

impl Report {
    pub fn render(&self, json: bool) -> String {
        if json {
            format!("{:#}", self.json)
        } else {
            self.text.clone()
        }
    }
}
