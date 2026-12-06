//! loft-tui: terminal front end for loft-ctl. It renders and calls out to
//! loft-ctl and its scripts for every action; fleet logic stays in bash.

use std::time::Duration;

use anyhow::Result;
use ratatui::{
    DefaultTerminal, Frame,
    crossterm::event::{self, Event, KeyCode, KeyEventKind},
    layout::{Constraint, Layout},
    style::Stylize,
    text::Line,
    widgets::{Block, Paragraph},
};

/// Release builds set LOFT_TUI_VERSION to the release tag; local builds report
/// the crate version.
pub const VERSION: &str = match option_env!("LOFT_TUI_VERSION") {
    Some(v) => v,
    None => env!("CARGO_PKG_VERSION"),
};

fn main() -> Result<()> {
    if std::env::args().nth(1).as_deref() == Some("--version") {
        println!("{VERSION}");
        return Ok(());
    }
    let terminal = ratatui::init();
    let result = run(terminal);
    ratatui::restore();
    result
}

fn run(mut terminal: DefaultTerminal) -> Result<()> {
    loop {
        terminal.draw(draw)?;
        if event::poll(Duration::from_millis(250))?
            && let Event::Key(key) = event::read()?
            && key.kind == KeyEventKind::Press
            && quits(key.code)
        {
            return Ok(());
        }
    }
}

fn quits(code: KeyCode) -> bool {
    matches!(code, KeyCode::Char('q') | KeyCode::Esc)
}

fn draw(frame: &mut Frame) {
    let [header, body] =
        Layout::vertical([Constraint::Length(3), Constraint::Fill(1)]).areas(frame.area());
    frame.render_widget(
        Paragraph::new(Line::from(format!("loft-tui {VERSION}")).bold()).block(Block::bordered()),
        header,
    );
    frame.render_widget(Paragraph::new("q to quit"), body);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn q_and_esc_quit() {
        assert!(quits(KeyCode::Char('q')));
        assert!(quits(KeyCode::Esc));
        assert!(!quits(KeyCode::Char('x')));
    }
}
