//! What the iOS fork adds to a run.

use std::fs;
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

use serde::Deserialize;
use serde_json::json;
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
    #[serde(borrow)]
    change: Option<Change<'a>>,
}

#[derive(Deserialize)]
struct Change<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
}

pub(crate) async fn follow_events(session: Rc<Session>, asks: Rc<Asks>) {
    let follow = async {
        loop {
            let params = json!({ "state": true });
            if let Ok(mut events) = session.watch("events.watch", params).await {
                read_ipv6(&session, &asks).await;
                while let Some(event) = events.recv().await {
                    match serde_json::from_str::<Told>(event.get()) {
                        Ok(told) if told.kind == "scriptNotification" => {
                            asks.tell(Ask::Notice { notice: &event });
                        }
                        Ok(Told {
                            change: Some(change),
                            ..
                        }) if ["general", "applied"].contains(&change.kind) => {
                            read_ipv6(&session, &asks).await;
                        }
                        _ => {}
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

async fn read_ipv6(session: &Session, asks: &Asks) {
    match session.general().await {
        Ok(general) => asks.tell(Ask::CoreIpv6 {
            on: general.ipv6 != Some(false),
        }),
        Err(error) => asks.log(&format!("Following IPv6: {}", error.message)),
    }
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
