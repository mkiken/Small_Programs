#!/usr/bin/env bash
set -euo pipefail

script_path="${1:-applesprict/piccoma/piccoma-reminder.applescript}"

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

# 期日抽出はシェルではなくページ内JavaScriptで行う
assert_contains 'read POSIX file (scriptFolder & "/extract-date.js")' 'date extraction library is loaded from extract-date.js'
assert_contains '" & extractDateJs & "' 'date extraction library is injected into the page javascript'
assert_contains 'extractDueDate(noticeText, new Date())' 'due date is extracted inside the page javascript'
assert_not_contains 'extract-date.sh' 'per-product shell invocation is removed'

# 対象作品ゼロのときはRemindersへのApple Event自体を発行しない
assert_contains 'set hasTargetProduct to false' 'target product presence is computed before touching Reminders'
assert_contains 'if hasTargetProduct then' 'reminders bulk fetch is guarded by target product presence'

# 遅いwhoseクエリは1回だけ、名前・期限・idはpropertiesで一括取得する
assert_contains 'properties of (reminders whose completed is false)' 'incomplete reminders are bulk-fetched with properties'
whose_count=$(/usr/bin/grep -Fc 'whose completed is false' "$script_path")
if [[ "$whose_count" -ne 1 ]]; then
	printf 'FAIL: expected exactly 1 whose query, found %s.\n' "$whose_count" >&2
	exit 1
fi

# 書き込みが必要なときだけ reminder id で参照し、判定はキャッシュ上で行う
assert_contains 'reminder id (item foundIndex of cachedIds)' 'updates resolve the reminder by cached id'
assert_contains 'item foundIndex of cachedDueDates' 'due date comparison uses the cached value'
assert_not_contains 'due date of existingReminder is not missing value' 'per-product due date read is removed'

# 統合モード（piccoma-openのrun script経由）からスクリプトフォルダを引数で受け取る
assert_contains 'on run argv' 'script accepts the script folder as an argument for the integrated mode'

# 未描画タブはLOADINGマーカーでポーリングし、取りこぼしを防ぐ
assert_contains "if (!titleNode) return 'LOADING';" 'per-tab javascript reports unrendered pages'
assert_contains 'if productInfo is not "LOADING" then return productInfo' 'polling exits as soon as the page is rendered'
assert_contains 'delay 0.2' 'early polling uses a short interval'
assert_contains 'delay 0.5' 'later polling backs off to the longer interval'
assert_contains '読み込みタイムアウト' 'timed-out tabs are reported in the alert'

# ウィンドウ不在・リストアクセス不可は明示アラートで停止する
assert_contains 'count of windows' 'chrome window presence is checked before use'
assert_contains 'Chromeのウィンドウがありません' 'missing chrome window shows an explicit alert'
assert_contains 'リマインダーリスト「漫画」にアクセスできません' 'missing reminders list shows an explicit alert'

# 期限切れリマインダーの自動完了（キャッシュ取得済みの実行時のみ、whoseクエリを増やさない）
assert_contains 'property autoCompleteExpired : true' 'expired cleanup toggle exists'
assert_contains 'if autoCompleteExpired and hasTargetProduct then' 'cleanup runs only when the reminders cache was fetched'
assert_contains 'set completed of' 'expired reminders are marked completed'
assert_contains '完了(期限切れ)' 'completed expired reminders are reported in the alert'

# 既存の期限の方が後なら更新せず、アラートで警告する
assert_contains '既存の期限の方が後のため更新なし' 'kept reminders are reported in the alert'
assert_contains 'my isExistingLater(item foundIndex of cachedDueDates, dueDate)' 'later existing due date is checked before updating'

compiled_script=$(/usr/bin/mktemp -t piccoma-reminder-test)
cleanup() {
	/bin/rm -f "$compiled_script"
}
trap cleanup EXIT

osacompile -o "$compiled_script" "$script_path"
# 順に: 既存が先 / 同じ / 既存が前 / 既存が期限なし
actual=$(osascript - "$compiled_script" <<'APPLESCRIPT'
on run argv
	set target to load script POSIX file (item 1 of argv)
	set newDate to current date
	set results to {}
	repeat with existingDate in {newDate + 60, newDate, newDate - 60, missing value}
		set end of results to target's isExistingLater(contents of existingDate, newDate)
	end repeat
	set AppleScript's text item delimiters to ","
	return results as text
end run
APPLESCRIPT
)
if [[ "$actual" != 'true,false,false,false' ]]; then
	printf 'FAIL: isExistingLater returned "%s".\n' "$actual" >&2
	exit 1
fi

printf 'PASS: piccoma-reminder consolidation is present.\n'
