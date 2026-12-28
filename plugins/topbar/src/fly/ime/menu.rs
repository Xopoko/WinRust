//! Standard editing commands for the owner-drawn Start search field.
use super::*;
use winrust_common::edits::menu::popup;

thread_local! {
    static ACTIVE: Cell<bool> = const { Cell::new(false) };
}

/// Keep Start open while Windows tracks the menu in its modal loop.
pub(in crate::fly) fn active() -> bool { ACTIVE.get() }

/// Mouse positions are in client pixels. A keyboard invocation opens by the caret.
pub(in crate::fly) unsafe fn show(hw: HWND, at: Option<POINT>) {
    if hw.is_null() || FLY.get() != Some(Kind::Start) || FH.get() != hw || active() || composing() { return }
    let pt = at.unwrap_or_else(|| {
        if let Some((x, _, bottom)) = ANCHOR.get() {
            POINT { x, y: bottom }
        } else {
            let mut r = RECT::default();
            GetClientRect(hw, &mut r);
            POINT { x: r.right / 2, y: r.bottom / 2 }
        }
    });
    let before = GetForegroundWindow();
    ACTIVE.set(true);
    let command = popup(hw, pt, can_execute);
    ACTIVE.set(false);
    if FLY.get() != Some(Kind::Start) || FH.get() != hw { return }
    // The modal menu may have consumed the only notification that another program took focus.
    let after = GetForegroundWindow();
    if after != before && after != hw {
        crate::fly::wnd::on_external_foreground();
    } else if let Some(cmd) = command {
        run_edit_command(hw, cmd);
    }
}
