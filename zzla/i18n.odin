// TUI text in English and Traditional Chinese. The CLI, control protocol and
// diagnostics stay in English.
package zzla

import "core:os"
import "core:strings"

Lang :: enum u8 {
	En,
	Zh_TW,
}

// `[ui] language` values, in SETTINGS order
LANGUAGE_SETTINGS := [?]string{"auto", "en", "zh-TW"}

LANG_NAMES := [Lang]string{
	.En    = "English",
	.Zh_TW = "繁體中文",
}

// main thread only
g_lang: Lang

Bilingual :: struct {
	en, zh: string,
}

tr :: proc {
	tr_strings,
	tr_bilingual,
}

tr_strings :: proc(en, zh: string) -> string {
	return g_lang == .Zh_TW ? zh : en
}

tr_bilingual :: proc(b: Bilingual) -> string {
	return tr_strings(b.en, b.zh)
}

// "auto" picks Chinese for any zh* locale (LC_ALL, LC_MESSAGES, LANG)
lang_resolve :: proc(setting: string) -> Lang {
	switch setting {
	case "en":    return .En
	case "zh-TW": return .Zh_TW
	}
	for name in ([]string{"LC_ALL", "LC_MESSAGES", "LANG"}) {
		if v := os.get_env(name, context.temp_allocator); v != "" {
			return strings.has_prefix(v, "zh") ? .Zh_TW : .En
		}
	}
	return .En
}
