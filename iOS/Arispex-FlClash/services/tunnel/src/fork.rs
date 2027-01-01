//! What the iOS fork adds to a run: what scripts post, and the mode a shortcut chose.

use std::fs;
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

use serde::Deserialize;
use serde_json::json;
use serde_json::value::RawValue;
use tokio::time::sleep;

use crate::error::Result;
use crate::platform::{Ask, Asks};
use crate::session::Session;

const REOPEN_AFTER: Duration = Duration::from_secs(1);
const MODES: [&str; 3] = ["rule", "global", "direct"];

#[derive(Deserialize)]
struct Told<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
}

/// Hands on what scripts post, for as long as the Core has the session.
pub(crate) async fn follow_notices(session: Rc<Session>, asks: Rc<Asks>) {
    let follow = async {
        loop {
            if let Ok(mut events) = session.watch("events.watch", json!({})).await {
                while let Some(event) = events.recv().await {
                    if is_notice(&event) {
                        asks.tell(Ask::Notice { notice: &event });
                    }
                }
            }
            sleep(REOPEN_AFTER).await;
        }
    };
    tokio::select! {
        () = session.gone() => {}
        () = follow => {}
    }
}

fn is_notice(event: &RawValue) -> bool {
    serde_json::from_str(event.get()).is_ok_and(|told: Told| told.kind == "scriptNotification")
}

/// Takes the mode `ModeWish.swift` left, if there is one.
pub(crate) async fn take_mode(shared: PathBuf, session: Rc<Session>) -> Result<()> {
    let left = shared.join("mode-tunnel");
    let Ok(mode) = fs::read_to_string(&left) else {
        return Ok(());
    };
    let _ = fs::remove_file(&left);
    if MODES.contains(&mode.as_str()) {
        let patch = json!({ "mode": mode });
        session.call("config.patch", Some(&patch)).await?;
    }
    Ok(())
}
