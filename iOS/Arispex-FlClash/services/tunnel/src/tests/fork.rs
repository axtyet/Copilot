use std::fs;

use serde_json::{json, Value};

use super::fake::{local, until};
use super::run::Rig;

fn left_mode(rig: &Rig, mode: &str) {
    fs::write(rig.file("../mode-tunnel"), mode).unwrap();
}

fn notices(rig: &Rig) -> Vec<Value> {
    let asked = rig.platform.asked.borrow();
    let notices = asked.iter().filter(|ask| ask["ask"] == "notice");
    notices.map(|ask| ask["notice"].clone()).collect()
}

#[tokio::test(start_paused = true)]
async fn what_a_script_posts_reaches_the_platform_and_nothing_else_does() {
    local(async {
        let rig = Rig::ios();
        let notice = json!({"type": "scriptNotification", "script": "a", "title": "b"});
        let told = json!({"sub": 0, "data": [{"type": "resourceUpdate"}, notice]});
        let (answers, events) = (&rig.core.answers, &rig.core.events);
        answers
            .borrow_mut()
            .insert("events.watch", json!({"sub": 0}));
        events.borrow_mut().insert("events.watch", told);
        let running = rig.up().await;
        until(|| !notices(&rig).is_empty()).await;
        assert_eq!(notices(&rig), [notice]);
        running.abort();
    })
    .await;
}

#[tokio::test(start_paused = true)]
async fn a_mode_a_shortcut_left_is_taken_once_at_the_start_and_later() {
    local(async {
        let rig = Rig::ios();
        left_mode(&rig, "global");
        let running = rig.up().await;
        let patched = || rig.core.params("config.patch");
        until(|| patched().len() == 1).await;
        assert!(!rig.file("../mode-tunnel").exists());

        left_mode(&rig, "direct");
        rig.platform.tell(json!({"tell": "modeWished"}));
        until(|| patched().len() == 2).await;
        assert_eq!(
            patched(),
            [json!({"mode": "global"}), json!({"mode": "direct"})]
        );

        left_mode(&rig, "script");
        rig.platform.tell(json!({"tell": "modeWished"}));
        until(|| !rig.file("../mode-tunnel").exists()).await;
        assert_eq!(patched().len(), 2);
        running.abort();
    })
    .await;
}

#[tokio::test(start_paused = true)]
async fn the_platform_hears_whether_the_core_has_ipv6_before_the_interface_and_as_it_changes() {
    local(async {
        let rig = Rig::ios();
        let core = &rig.core;
        let answer = |method, answer| core.answers.borrow_mut().insert(method, answer);
        answer("events.watch", json!({"sub": 2}));
        answer("config.general", json!({"mixedPort": 7890, "ipv6": false}));
        let running = rig.up().await;
        let told = || {
            let asked = rig.platform.asked.borrow();
            let told = asked.iter().filter(|ask| ask["ask"] == "coreIpv6");
            told.map(|ask| ask["on"] == true).collect::<Vec<_>>()
        };
        let at = |name| {
            let asked = rig.platform.asked.borrow();
            asked.iter().position(|ask| ask["ask"] == name)
        };
        assert!(at("coreIpv6") < at("establish"));
        until(|| told() == [false, false]).await;

        answer("config.general", json!({"mixedPort": 7890, "ipv6": true}));
        let change = json!({"type": "stateChanged", "change": {"type": "general", "ipv6": true}});
        let event = json!({"sub": 2, "data": [change]});
        core.reply(json!({"method": "$/event", "params": event}));
        until(|| told().last() == Some(&true)).await;
        running.abort();
    })
    .await;
}
