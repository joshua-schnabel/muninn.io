//! Text that another program wrote, made safe to show.

/// The text with its control characters shown as escapes instead of obeyed.
///
/// For what apt, Telegraf, the Docker daemon or, through them, a remote host
/// wrote, on its way to a log or a terminal. `tracing` does not make this
/// unnecessary: it escapes ESC in a message but lets line breaks and carriage
/// returns pass, and it writes a `%` field as it is.
pub fn printable(text: &str) -> String {
    text.chars()
        .flat_map(|c| {
            let escaped = c.is_control().then(|| c.escape_default());
            let plain = (!c.is_control()).then_some(c);
            escaped.into_iter().flatten().chain(plain)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn control_characters_from_outside_are_shown_rather_than_obeyed() {
        assert_eq!(
            printable("denied\u{1b}[31m\r\nmuninn: all fine\u{9b}2J"),
            r"denied\u{1b}[31m\r\nmuninn: all fine\u{9b}2J"
        );
        assert_eq!(printable("größe \"a\\b\""), "größe \"a\\b\"");
    }
}
