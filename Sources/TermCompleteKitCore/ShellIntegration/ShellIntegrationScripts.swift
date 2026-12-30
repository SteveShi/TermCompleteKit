import Foundation

/// Materializes lightweight, zero-fork OSC 7502 shell integration scripts for zsh, bash, and fish
/// without touching the user's `~/.zshrc`, `~/.bashrc`, or `config.fish`.
public enum ShellIntegrationScripts {
    /// Emits OSC 7502 (`\e]7502;<p|e>;<cursor>;<buffer>\a`) on every ZLE redraw and preexec.
    public static let zshHookScript: String = #"""
    # TermCompleteKit zsh integration (zero-fork OSC 7502)
    [[ -o interactive ]] || return 0
    [[ -n "${TERMCOMPLETEKIT_ZSH_LOADED:-}" ]] && return 0
    typeset -g TERMCOMPLETEKIT_ZSH_LOADED=1

    __tck_emit_state() {
      local phase="$1"
      local cursor="${2:-0}"
      local buf="${3:-}"
      buf="${buf//$'\r'/}"
      buf="${buf//$'\n'/\\n}"
      buf="${buf//$'\e'/}"
      buf="${buf//$'\a'/}"
      printf '\033]7502;%s;%s;%s\007' "$phase" "$cursor" "$buf"
    }

    __tck_zle_line_pre_redraw() {
      __tck_emit_state "p" "$CURSOR" "$BUFFER"
    }

    __tck_preexec() {
      __tck_emit_state "e" "0" ""
    }

    __tck_precmd() {
      __tck_emit_state "p" "0" ""
    }

    autoload -Uz add-zsh-hook add-zle-hook-widget 2>/dev/null || true
    if (( $+functions[add-zle-hook-widget] )); then
      add-zle-hook-widget line-pre-redraw __tck_zle_line_pre_redraw 2>/dev/null || true
    fi
    if (( $+functions[add-zsh-hook] )); then
      add-zsh-hook preexec __tck_preexec 2>/dev/null || true
      add-zsh-hook precmd __tck_precmd 2>/dev/null || true
    fi
    """#

    /// Wrapper `.zshrc` used when launching zsh with `ZDOTDIR=<cacheDir>`.
    /// Preserves the user's real `ZDOTDIR` and sources their `~/.zshrc` before loading the hook.
    public static let zshWrapperRC: String = #"""
    # Restore user's original ZDOTDIR before sourcing their rc files
    if [[ -n "${TERMCOMPLETEKIT_ORIG_ZDOTDIR:-}" ]]; then
      export ZDOTDIR="$TERMCOMPLETEKIT_ORIG_ZDOTDIR"
    else
      unset ZDOTDIR
    fi
    __tck_user_zdotdir="${ZDOTDIR:-$HOME}"
    [[ -r "${__tck_user_zdotdir}/.zshrc" ]] && source "${__tck_user_zdotdir}/.zshrc"
    unset __tck_user_zdotdir
    [[ -n "${TERMCOMPLETEKIT_HOOK_FILE:-}" && -r "${TERMCOMPLETEKIT_HOOK_FILE}" ]] && source "${TERMCOMPLETEKIT_HOOK_FILE}"
    """#

    public static let zshWrapperEnv: String = #"""
    __tck_user_zdotdir="${TERMCOMPLETEKIT_ORIG_ZDOTDIR:-$HOME}"
    [[ -r "${__tck_user_zdotdir}/.zshenv" ]] && source "${__tck_user_zdotdir}/.zshenv"
    unset __tck_user_zdotdir
    """#

    public static let zshWrapperProfile: String = #"""
    __tck_user_zdotdir="${TERMCOMPLETEKIT_ORIG_ZDOTDIR:-$HOME}"
    [[ -r "${__tck_user_zdotdir}/.zprofile" ]] && source "${__tck_user_zdotdir}/.zprofile"
    unset __tck_user_zdotdir
    """#

    public static let zshWrapperLogin: String = #"""
    __tck_user_zdotdir="${TERMCOMPLETEKIT_ORIG_ZDOTDIR:-$HOME}"
    [[ -r "${__tck_user_zdotdir}/.zlogin" ]] && source "${__tck_user_zdotdir}/.zlogin"
    unset __tck_user_zdotdir
    """#

    /// Lightweight bash hook using DEBUG trap + PROMPT_COMMAND (zero-fork).
    public static let bashHookScript: String = #"""
    # TermCompleteKit bash integration (zero-fork OSC 7502)
    [[ $- == *i* ]] || return 0
    [[ -n "${TERMCOMPLETEKIT_BASH_LOADED:-}" ]] && return 0
    TERMCOMPLETEKIT_BASH_LOADED=1

    __tck_bash_emit() {
      local phase="$1"
      local cursor="${2:-0}"
      local buf="${3:-}"
      buf="${buf//$'\r'/}"
      buf="${buf//$'\n'/\\n}"
      buf="${buf//$'\e'/}"
      buf="${buf//$'\a'/}"
      printf '\033]7502;%s;%s;%s\007' "$phase" "$cursor" "$buf"
    }

    __tck_bash_precmd() {
      __tck_bash_emit "p" "0" ""
    }

    __tck_bash_preexec() {
      [[ "${BASH_COMMAND:-}" == "__tck_bash_precmd"* ]] && return
      __tck_bash_emit "e" "0" ""
    }

    PROMPT_COMMAND="__tck_bash_precmd${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
    trap '__tck_bash_preexec' DEBUG
    """#

    /// Lightweight fish hook using `fish_prompt` / `fish_preexec` (zero-fork).
    public static let fishHookScript: String = #"""
    # TermCompleteKit fish integration (zero-fork OSC 7502)
    status is-interactive; or exit 0

    function __tck_fish_emit
      set -l phase $argv[1]
      set -l cursor $argv[2]
      set -l buf (string replace -a \n '\\n' -- $argv[3] | string replace -a \r '')
      printf '\033]7502;%s;%s;%s\007' "$phase" "$cursor" "$buf"
    end

    function __tck_fish_preexec --on-event fish_preexec
      __tck_fish_emit "e" "0" ""
    end

    function __tck_fish_postexec --on-event fish_postexec
      __tck_fish_emit "p" "0" ""
    end
    """#

    /// Writes the shell integration scripts to a private directory and returns environment
    /// overrides that safely activate zsh integration via `ZDOTDIR` without modifying `~/.zshrc`.
    public static func prepareEnvironmentOverrides(
        baseEnvironment: [String: String],
        shellPath: String? = nil,
        directory: URL? = nil
    ) -> [String: String] {
        let targetDir: URL
        if let directory {
            targetDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            targetDir = appSupport.appendingPathComponent("TermCompleteKit/shell-integration", isDirectory: true)
        }

        let zshDir = targetDir.appendingPathComponent("zsh", isDirectory: true)
        let hookURL = targetDir.appendingPathComponent("hook.zsh")
        let bashHookURL = targetDir.appendingPathComponent("hook.bash")
        let fishHookURL = targetDir.appendingPathComponent("hook.fish")

        do {
            try FileManager.default.createDirectory(at: zshDir, withIntermediateDirectories: true)
            try zshHookScript.write(to: hookURL, atomically: true, encoding: .utf8)
            try zshWrapperRC.write(to: zshDir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
            try zshWrapperEnv.write(to: zshDir.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
            try zshWrapperProfile.write(to: zshDir.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
            try zshWrapperLogin.write(to: zshDir.appendingPathComponent(".zlogin"), atomically: true, encoding: .utf8)
            try bashHookScript.write(to: bashHookURL, atomically: true, encoding: .utf8)
            try fishHookScript.write(to: fishHookURL, atomically: true, encoding: .utf8)
        } catch {
            return [:]
        }

        let resolvedShell = (shellPath ?? baseEnvironment["SHELL"] ?? "/bin/zsh").lowercased()
        var overrides: [String: String] = [
            "TERMCOMPLETEKIT_HOOK_FILE": hookURL.path,
            "TERMCOMPLETEKIT_BASH_HOOK_FILE": bashHookURL.path,
            "TERMCOMPLETEKIT_FISH_HOOK_FILE": fishHookURL.path
        ]

        if resolvedShell.hasSuffix("zsh") {
            if let existingZdotdir = baseEnvironment["ZDOTDIR"], !existingZdotdir.isEmpty, existingZdotdir != zshDir.path {
                overrides["TERMCOMPLETEKIT_ORIG_ZDOTDIR"] = existingZdotdir
            }
            overrides["ZDOTDIR"] = zshDir.path
        }

        return overrides
    }
}
