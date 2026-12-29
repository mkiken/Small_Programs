-- ピッコマの「¥0+」と「爆読み¥0」の漫画詳細ページのうち、リマインダー「漫画」に未登録の作品をN件開く
-- Chromeなどからサービスで呼んだり、osascriptコマンドで呼んだりとサービス経由だととても重いので、automatorからアプリケーションとして起動するとよい
-- ログイン切れ時はピッコマのXログインを開き、本棚へ戻るのを待って処理を続行する
-- 作品タブは間隔を空けて開き、Too Many Requestsになったタブは間隔を空けて再読込する
-- フラグ: --count N でページ数、--max-scan N で本棚の先頭から調べる対象作品数、--silent で完了アラート抑制（1件も開かなかったときは表示）、--reminder で開いた作品タブに対して piccoma-reminder.applescript を続けて実行する

on run argv
	-- フラグ解析
	set showAlert to true
	set runReminder to false
	set pageCount to 5 -- デフォルト値
	set maxScanCount to 100 -- 本棚の先頭から調べる対象作品数のデフォルト値
	set maxPageCount to 20 -- 誤指定によるタブの大量オープンを防ぐ上限

	set i to 1
	repeat while i <= (count of argv)
		set arg to item i of argv
		if arg is "--silent" or arg is "-s" then
			set showAlert to false
		else if arg is "--reminder" or arg is "-r" then
			set runReminder to true
		else if arg is "--count" or arg is "-c" then
			if i + 1 <= (count of argv) then
				try
					set pageCount to (item (i + 1) of argv as integer)
					if pageCount < 1 or pageCount > maxPageCount then
						display dialog "ページ数には1〜" & maxPageCount & "の数値を指定してください。" with icon stop with title "引数エラー"
						error number -128
					end if
					set i to i + 1
				on error
					display dialog "ページ数には数値を指定してください。" with icon stop with title "引数エラー"
					error number -128
				end try
			else
				display dialog "--countフラグにはページ数を指定してください。" with icon stop with title "引数エラー"
				error number -128
			end if
		else if arg is "--max-scan" or arg is "-m" then
			if i + 1 <= (count of argv) then
				try
					set maxScanCount to (item (i + 1) of argv as integer)
				on error
					display dialog "調査件数には数値を指定してください。" with icon stop with title "引数エラー"
					error number -128
				end try
				if maxScanCount < 1 then
					display dialog "調査件数には1以上の数値を指定してください。" with icon stop with title "引数エラー"
					error number -128
				end if
				set i to i + 1
			else
				display dialog "--max-scanフラグには調査件数を指定してください。" with icon stop with title "引数エラー"
				error number -128
			end if
		end if
		set i to i + 1
	end repeat


	set startTime to (current date)
	set tabOpenInterval to 0.5 -- 作品タブを開く間隔（秒）
	set openedCount to 0

	tell application "Google Chrome"
		activate
		set theWindow to make new window

		-- お気に入りページを新規ウィンドウの最初のタブで開く
		tell theWindow
			set historyTab to active tab
			set URL of historyTab to "https://piccoma.com/web/bookshelf/bookmark"
			set bookshelfState to my waitForBookshelfLoaded(historyTab)

			-- ログイン切れならXログインを開き、本棚へ戻るまで待って再判定する
			if bookshelfState is "login_required" then
				set URL of historyTab to "https://piccoma.com/web/acc/twitter/signin?next_url=/web/bookshelf/bookmark"
				if my waitForLoginReturn(historyTab) then
					set bookshelfState to my waitForBookshelfLoaded(historyTab)
				end if
			end if

			if bookshelfState is not "ready" and bookshelfState is not "no_target" then
				display alert "本棚を開けませんでした" message "ログイン状態を確認してから再実行してください。" as critical
				error number -128
			end if

			-- 対象バッジを持つリンクと作品名を「URL<TAB>作品名」の行で取得（対象作品なしが確定していればJavaScript実行ごと省く）
			set targetLinks to ""
			if bookshelfState is "ready" then
				set targetLinks to (execute historyTab javascript "
	                       (function() {
	                               const links = [];
	                               const seen = new Set();
	                               const badges = document.querySelectorAll('.PCOM-prdList_badge_freeplus, .PCOM-prdList_badge_bingefree');
	                               for (let i = 0; i < badges.length && links.length < " & maxScanCount & "; i++) {
	                                       const badge = badges[i];
	                                       const link = badge.closest('a');
	                                       if (link && link.href && !seen.has(link.href)) {
	                                               seen.add(link.href);
	                                               const cover = link.querySelector('img[alt]');
	                                               const title = cover ? cover.alt.trim().replace(/\\s/g, ' ') : '';
	                                               links.push(link.href + '\\t' + title);
	                                       }
	                               }
	                               return links.join('\\n');
	                       })()
	               ") as text
			end if

			-- リマインダー未登録の作品だけを新しいタブで開く（Too Many Requests予防のためタブ間に短い待機を入れる）
			if targetLinks is not "" then
				set registeredTitles to my fetchActiveTitles(startTime)
				repeat with linkLine in my splitText(targetLinks, linefeed)
					if openedCount ≥ pageCount then exit repeat
					-- Chromeのtell内ではtabがタブのクラスと解釈されるため、タブ文字は文字コードで指定する
					set {linkURL, linkTitle} to my splitText(linkLine as text, character id 9)
					if registeredTitles does not contain {linkTitle} then
						if openedCount > 0 then delay tabOpenInterval
						make new tab with properties {URL:linkURL}
						set openedCount to openedCount + 1
					end if
				end repeat
			end if
		end tell
	end tell

	-- 新規ウィンドウなので本棚タブが1番、作品タブは2番以降。429になったタブだけ間隔を空けて再読込する
	if openedCount > 0 then my recoverRateLimitedTabs(theWindow, 2, openedCount + 1, tabOpenInterval)

	-- 統合モード: 開いた作品タブへ続けてリマインダー登録までを一気に実行する（ページ読み込み待ちはreminder側のポーリングが担う）
	-- run script内ではpath to meが呼び出し元を指すため、スクリプトフォルダを引数で渡す
	set reminderExecuted to false
	if runReminder and openedCount > 0 then
		set scriptFolder to (do shell script "dirname " & quoted form of POSIX path of (path to me))
		set reminderSource to read POSIX file (scriptFolder & "/piccoma-reminder.applescript") as «class utf8»
		run script reminderSource with parameters {scriptFolder}
		set reminderExecuted to true
	end if

	set endTime to (current date)
	set elapsedSeconds to (endTime - startTime) as integer

	-- 1件も開かなかったときは、無反応に見えないよう--silentでも知らせる
	if (showAlert and not reminderExecuted) or openedCount is 0 then
		set alertMessage to "実行時間: " & elapsedSeconds & "秒"
		if bookshelfState is "no_target" then set alertMessage to "対象作品はありませんでした。" & return & alertMessage
		if bookshelfState is "ready" and openedCount is 0 then set alertMessage to "未登録の対象作品はありませんでした。" & return & alertMessage
		display alert "オープン完了" message alertMessage
	end if
end run

-- 「漫画」リストの未完了リマインダーから、登録済みとみなす作品名の一覧を取得する（遅いwhoseクエリはここの1回だけ）
on fetchActiveTitles(now)
	set reminderNames to {}
	set reminderDueDates to {}
	try
		tell application "Reminders"
			tell list "漫画"
				set reminderProps to properties of (reminders whose completed is false)
			end tell
			repeat with reminderRec in reminderProps
				set end of reminderNames to name of reminderRec
				set end of reminderDueDates to due date of reminderRec
			end repeat
		end tell
	on error
		display alert "リマインダーリスト「漫画」にアクセスできません" message "Remindersに「漫画」リストが存在するか、アクセス許可を確認してから再実行してください。" as critical
		error number -128
	end try
	return my activeTitles(reminderNames, reminderDueDates, now)
end fetchActiveTitles

-- 期限切れは新しい期限を取り直すため未登録扱いとし、残りを「爆読み¥0」の接頭辞なしの作品名で返す
on activeTitles(reminderNames, reminderDueDates, now)
	set bingeFreePrefix to "【爆読み¥0】"
	set titles to {}
	repeat with i from 1 to (count of reminderNames)
		set reminderName to item i of reminderNames
		set reminderDueDate to item i of reminderDueDates
		if reminderDueDate is missing value or reminderDueDate ≥ now then
			if reminderName starts with bingeFreePrefix and reminderName is not bingeFreePrefix then
				set reminderName to text ((count of bingeFreePrefix) + 1) thru -1 of reminderName
			end if
			set end of titles to reminderName
		end if
	end repeat
	return titles
end activeTitles

on splitText(theText, delimiter)
	set oldDelims to AppleScript's text item delimiters
	set AppleScript's text item delimiters to delimiter
	set splitItems to text items of theText
	set AppleScript's text item delimiters to oldDelims
	return splitItems
end splitText

-- 固定delayの代わりに本棚ページの読み込み完了をポーリングで待ち、最終状態を返す
-- "ready": 対象バッジあり / "no_target": 作品リスト描画済みだが対象バッジなし / それ以外: 失敗（login_required, not_bookshelf, loading など）
-- 読み込み待ちとログイン検証を1つのJavaScriptに統合してあるので、ログイン切れはポーリング途中でも即座に確定する
on waitForBookshelfLoaded(theTab)
	set loadState to "script_error"
	repeat with attempt from 1 to 24
		set loadState to "script_error"
		try
			tell application "Google Chrome"
				set loadState to (execute theTab javascript "
					(function() {
						if (location.hostname.endsWith('piccoma.com') && location.pathname.startsWith('/web/acc/')) return 'login_required';
						if (!location.hostname.endsWith('piccoma.com') || location.pathname !== '/web/bookshelf/bookmark') return 'not_bookshelf';
						if (document.querySelector('.PCOM-prdList_badge_freeplus, .PCOM-prdList_badge_bingefree')) return 'ready';
						const bodyText = (document.body ? document.body.innerText : '').trim();
						if (/ログインしてください|ログインが必要|ログインする|会員登録|メールアドレス|パスワード|login/i.test(bodyText)) return 'login_required';
						// 作品リンクは描画済みなのに対象バッジが無ければ、対象作品なしと確定して待たずに戻る
						if (document.readyState === 'complete' && document.querySelector('a[href*=\"/web/product/\"]')) return 'no_target';
						if (document.readyState !== 'complete') return 'loading';
						if (bodyText.length === 0) return 'empty';
						return 'rendering';
					})()
				") as text
			end tell
		end try
		if loadState is "ready" or loadState is "no_target" or loadState is "login_required" then return loadState
		-- 遷移直後は前ページのURLが見えることがあるため、not_bookshelfは約3秒粘ってから確定させる
		if loadState is "not_bookshelf" and attempt ≥ 10 then return loadState
		-- 読み込み完了の直後を逃さないよう序盤は短い間隔で、以降は0.5秒間隔に戻す
		if attempt ≤ 5 then
			delay 0.2
		else
			delay 0.5
		end if
	end repeat
	return loadState
end waitForBookshelfLoaded

-- Xログイン中はタブのURLが本棚へ戻るのを約120秒ポーリングする
-- XのOAuth認可画面（ピッコマ宛てのみ）では「連携アプリを認証」ボタンを1回だけ自動で押す
on waitForLoginReturn(theTab)
	set authorizeClicked to false
	repeat with attempt from 1 to 240
		try
			tell application "Google Chrome"
				set currentURL to URL of theTab
				if currentURL starts with "https://piccoma.com/web/bookshelf/bookmark" then return true
				if not authorizeClicked and currentURL starts with "https://api.x.com/oauth/" and currentURL contains "oauth_callback=https%3A%2F%2Fpiccoma.com%2F" then
					set clickResult to (execute theTab javascript "
						(function() {
							const btn = document.querySelector('#oauth_form input[type=\"submit\"]:not(#cancel)');
							if (!btn) return 'no_button';
							btn.click();
							return 'clicked';
						})()
					") as text
					if clickResult is "clicked" then set authorizeClicked to true
				end if
			end tell
		end try
		delay 0.5
	end repeat
	return false
end waitForLoginReturn

-- 作品タブがToo Many Requestsページ（白背景に文字だけ）になっていないか確認し、該当タブだけ間隔を空けて再読込する
-- 状態: "ok" 作品ページ描画済みなど / "rate_limited" 429ページ / "loading" 読み込み中。読み込み中のタブは落ち着くまでポーリングする
-- 最大3ラウンドで諦める（残ったタブは--reminder時にreminder側の読み込み失敗として報告される）
on recoverRateLimitedTabs(theWindow, firstTabIndex, lastTabIndex, tabOpenInterval)
	repeat with roundNumber from 1 to 3
		set limitedIndexes to {}
		repeat with tabIndex from firstTabIndex to lastTabIndex
			set tabState to "loading"
			repeat with attempt from 1 to 12
				try
					tell application "Google Chrome"
						set tabState to (execute (tab tabIndex of theWindow) javascript "
							(function() {
								if (document.querySelector('.PCM-productTitle')) return 'ok';
								const bodyText = (document.body ? document.body.innerText : '');
								if (/too many requests|429/i.test(document.title + ' ' + bodyText.slice(0, 500))) return 'rate_limited';
								if (document.readyState !== 'complete') return 'loading';
								return 'ok';
							})()
						") as text
					end tell
				end try
				if tabState is not "loading" then exit repeat
				if attempt ≤ 5 then
					delay 0.2
				else
					delay 0.5
				end if
			end repeat
			if tabState is "rate_limited" then set end of limitedIndexes to tabIndex
		end repeat

		if (count of limitedIndexes) is 0 then return
		-- 制限が解けるのを待ってから、間隔を空けて再読込する
		delay 2
		repeat with limitedIndex in limitedIndexes
			try
				tell application "Google Chrome" to reload (tab (contents of limitedIndex) of theWindow)
			end try
			delay tabOpenInterval
		end repeat
	end repeat
end recoverRateLimitedTabs
