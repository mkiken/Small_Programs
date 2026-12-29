#!/usr/bin/env bash
set -euo pipefail

script_path="${1:-applesprict/piccoma/piccoma-open.applescript}"
reminder_script_path="${2:-applesprict/piccoma/piccoma-reminder.applescript}"

assert_contains() {
	local needle="$1"
	local description="$2"

	if ! /usr/bin/grep -Fq "$needle" "$script_path"; then
		printf 'FAIL: %s\nMissing: %s\n' "$description" "$needle" >&2
		exit 1
	fi
}

assert_not_contains() {
	local needle="$1"
	local description="$2"

	if /usr/bin/grep -Fq "$needle" "$script_path"; then
		printf 'FAIL: %s\nForbidden: %s\n' "$description" "$needle" >&2
		exit 1
	fi
}

assert_order() {
	local first="$1"
	local second="$2"
	local description="$3"
	local first_line
	local second_line

	first_line=$(/usr/bin/grep -Fn "$first" "$script_path" | /usr/bin/head -n 1 | /usr/bin/cut -d: -f1 || true)
	second_line=$(/usr/bin/grep -Fn "$second" "$script_path" | /usr/bin/head -n 1 | /usr/bin/cut -d: -f1 || true)

	if [[ -z "$first_line" || -z "$second_line" || "$first_line" -ge "$second_line" ]]; then
		printf 'FAIL: %s\nExpected "%s" before "%s".\n' "$description" "$first" "$second" >&2
		exit 1
	fi
}

assert_contains 'on waitForBookshelfLoaded(theTab)' 'bookshelf load polling handler exists'
assert_contains 'my waitForBookshelfLoaded(historyTab)' 'bookshelf load is polled after navigation'
assert_order 'my waitForBookshelfLoaded(historyTab)' 'set targetLinks to (execute historyTab javascript "' 'load polling runs before target link extraction'
assert_contains "return 'login_required'" 'login detection is merged into the polling javascript'
assert_contains "return 'not_bookshelf'" 'URL validation is merged into the polling javascript'
assert_contains "return 'no_target'" 'rendered-but-no-badge state short-circuits the polling wait'
assert_contains 'a[href*=\"/web/product/\"]' 'product links are used to detect a rendered bookshelf list'
assert_not_contains 'on assertBookshelfOpened' 'separate post-polling assertion round trip is removed'
assert_contains 'display alert "本棚を開けませんでした"' 'fatal bookshelf failure alert is shown'
assert_contains 'ログイン状態を確認してから再実行してください。' 'alert explains login/session recovery'
assert_contains 'error number -128' 'bookshelf failure terminates abnormally'
assert_not_contains 'delay 3' 'fixed page-load delay is replaced by polling'
assert_not_contains 'delay 1 ' 'per-tab fixed delay is removed'
assert_contains 'delay 0.2' 'early polling uses a short interval to catch fast loads'
assert_contains 'delay 0.5' 'later polling backs off to the longer interval'
assert_order 'delay 0.2' 'delay 0.5' 'short interval comes before the backoff interval'

# ログイン切れ時はXログインを開き、本棚へ戻るのを待つ
assert_contains "location.pathname.startsWith('/web/acc/')" 'signin page is detected immediately as login_required'
assert_contains '/web/acc/twitter/signin?next_url=/web/bookshelf/bookmark' 'X login url is opened when logged out'
assert_contains 'on waitForLoginReturn(theTab)' 'login return polling handler exists'
assert_order 'my waitForLoginReturn(historyTab)' 'display alert "本棚を開けませんでした"' 'login return is awaited before the failure alert'

# XのOAuth認可画面ではピッコマ宛てに限り連携アプリ認証ボタンを自動で押す
assert_contains '#oauth_form input[type=\"submit\"]:not(#cancel)' 'authorize button is clicked without touching cancel'
assert_contains 'oauth_callback=https%3A%2F%2Fpiccoma.com%2F' 'auto-authorize is limited to piccoma callbacks'
assert_contains 'set authorizeClicked to true' 'authorize button is clicked only once'

# 作品タブは間隔を空けて開き、Too Many Requestsになったタブだけ再読込する
assert_contains 'set tabOpenInterval to 0.5' 'tab open interval is defined'
assert_contains 'delay tabOpenInterval' 'tabs are opened with a pause between them'
assert_contains 'on recoverRateLimitedTabs(' 'rate limit recovery handler exists'
assert_contains '/too many requests|429/i' 'rate limited pages are detected by text'
assert_contains 'reload (tab' 'rate limited tabs are reloaded'
assert_order 'make new tab with properties {URL:linkURL}' 'my recoverRateLimitedTabs(' 'recovery runs after tabs are opened'
assert_order 'my recoverRateLimitedTabs(' 'run script reminderSource' 'recovery runs before the reminder chain'

# --reminder 統合モード: 開いた作品タブへ続けてリマインダー登録まで実行する
assert_contains 'arg is "--reminder" or arg is "-r"' 'reminder integration flag is parsed'
assert_contains '/piccoma-reminder.applescript' 'reminder script source is loaded from the script folder'
assert_contains 'run script reminderSource with parameters {scriptFolder}' 'integrated mode chains into piccoma-reminder with the script folder'
assert_order 'make new tab with properties {URL:linkURL}' 'run script reminderSource' 'tabs are opened before the reminder chain runs'
assert_contains 'if runReminder and openedCount > 0' 'reminder chain runs only when target tabs were opened'
assert_contains 'if (showAlert and not reminderExecuted) or openedCount is 0 then' 'open alert is suppressed by the reminder chain or --silent, except when nothing was opened'

# --count の上限で誤指定によるタブの大量オープンを防ぐ
assert_contains 'set maxPageCount to 20' 'page count upper bound constant exists'
assert_contains 'pageCount > maxPageCount' 'page count upper bound is enforced'

# 登録済み作品は開かず、本棚の調査件数は --max-scan で制限する
assert_contains 'arg is "--max-scan" or arg is "-m"' 'scan limit flag is parsed'
assert_contains 'set maxScanCount to 100' 'scan limit defaults to 100'
assert_contains 'links.length < " & maxScanCount & "' 'link extraction is bounded by the scan limit'
assert_contains 'splitText(linkLine as text, character id 9)' 'tab character is not confused with the Chrome tab class'
assert_contains 'if openedCount ≥ pageCount then exit repeat' 'page count applies to opened tabs only'
assert_order 'my fetchActiveTitles(startTime)' 'make new tab with properties {URL:linkURL}' 'registered titles are fetched before tabs are opened'
assert_contains 'リマインダーリスト「漫画」にアクセスできません' 'missing reminders list shows an explicit alert'
assert_contains '未登録の対象作品はありませんでした。' 'nothing-to-open result is reported'

compiled_script=$(/usr/bin/mktemp -t piccoma-open-test)
cleanup() {
	/bin/rm -f "$compiled_script"
}
trap cleanup EXIT

for target in "$script_path" "$reminder_script_path"; do
	if ! compile_output=$(osacompile -o "$compiled_script" "$target" 2>&1); then
		printf 'FAIL: %s does not compile.\n%s\n' "$target" "$compile_output" >&2
		exit 1
	fi
done

# 期限切れは除外し、期限が未来または期限なしの作品だけを接頭辞なしの名前で返す
osacompile -o "$compiled_script" "$script_path"
actual=$(osascript - "$compiled_script" <<'APPLESCRIPT'
on run argv
	set target to load script POSIX file (item 1 of argv)
	set baseDate to current date
	set titles to target's activeTitles({"未来", "期限なし", "期限切れ", "【爆読み¥0】接頭辞付き"}, {baseDate + 60, missing value, baseDate - 60, baseDate + 60}, baseDate)
	set AppleScript's text item delimiters to ","
	return titles as text
end run
APPLESCRIPT
)
if [[ "$actual" != '未来,期限なし,接頭辞付き' ]]; then
	printf 'FAIL: activeTitles returned "%s".\n' "$actual" >&2
	exit 1
fi

printf 'PASS: piccoma-open bookshelf handling is present.\n'
