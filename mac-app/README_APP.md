# VPNGateOneClick macOS App

Phase 1 のローカル開発版として、Swift 製のメニューバーアプリ骨格を用意します。  
現段階では Apple Silicon 専用の想定で、署名・公証・DMG化は行いません。

## 目的

- 既存の Python エンジンを呼び出す
- メニューバーから国別接続操作を行う
- `curl -4` で IPv4 確認を行う
- `logs/` を Finder で開く
- 将来の OpenVPN 同梱に向けて探索順と依存関係を整理する

## 現状

- アプリ名: `VPNGateOneClick`
- Swift Package ベース
- `dryRun = true` がデフォルト
- `Dry Run Mode` をオフにすると real-connect モードの実行設計になる
- 現段階では bundled openvpn ではなく system openvpn を使う

## フォルダ構成

- `Package.swift`
- `Sources/`
- `Resources/vpngate_connect.py`
- `Resources/openvpn-placeholder.txt`

## 起動方法

1. `mac-app/` を Xcode で開くか、`Package.swift` を Xcode で開く
2. `VPNGateOneClick` 実行ターゲットを起動する
3. メニューバーに `VPNGateOneClick` が現れる

Xcode が使えない場合は、ローカル開発中の確認として `swift run` でも起動できる構成を目指しています。

## メニュー項目

- `Status: ...`
- `Current IPv4: ...`
- `Japan — Connect`
- `United States — Connect`
- `Korea — Connect`
- 他の初期国リスト
- `Check IPv4`
- `Open Latest Log`
- `Open Logs Folder`
- `Settings...`
- `Quit`

国リストから接続する方式に変更しています。  
接続中の国だけにチェックマークが付き、その国の行は `Disconnect` として動作します。  
接続状態はメニュー先頭の `Status:` 行で確認します。  
`Requested:` にはユーザーが押した国を表示し、`Exit Country:` には検証済みの出口国コードを表示します。  
`Dry Run Mode` だけは `Settings...` 内でチェックマーク付き ON/OFF を示します。
`Refresh Server List` を押すと VPN Gate CSV を再取得し、各国の候補数を表示します。  
国リストは VPN Gate CSV から `OpenVPN_ConfigData_Base64` がある候補だけを自動集計し、候補数の多い順に並べます。  
候補数が 0 の国は `No server` と表示され、`Show unavailable countries` の設定に応じて表示または非表示にできます。

## Python エンジン連携

- バンドル内の `Resources/vpngate_connect.py` を呼び出します。
- 出力先は環境変数 `VPNGATE_OUTPUT_BASE_DIR` でリポジトリ直下へ固定します。
- 将来の OpenVPN 同梱に備え、`--openvpn-path` と `VPNGATE_OPENVPN_PATH` を Python 側で受け取れるようにしています。
- real-connect では `osascript` の `do shell script ... with administrator privileges` を使う暫定実装です。
- real-connect では macOS の管理者パスワード入力が必要です。
- `sudo` 相当の環境では PATH が消えることがあるため、Python CLI 側で `/opt/homebrew/sbin/openvpn` などを自動検出します。
- real-connect 時は `/tmp/vpngate-oneclick-runtime` を出力先として使います。
- 理由は、管理者権限で起動した OpenVPN が `Documents` 配下の `.ovpn` を読めない場合があるためです。
- `Settings...` では今後、候補数や国リスト構成を変更できるようにする予定です。
- `Top Candidates` は `3 / 5 / 10 / 20` から選べます。初期値は `10` です。
- `Candidate Timeout` は `10 / 20 / 30 sec` から選べます。初期値は `20 sec` です。
- `Prefer TCP 443 when available` は TCP 443 候補を優先する設定で、UDP 候補を除外するフィルタではありません。
- `Strict Exit Country Mode` は初期値 ON です。外部IP判定の国コードが requested country と一致しない candidate は捨てて次候補へ進みます。
- `Admin Mode` は `Ask Every Time / Use Passwordless Sudo if Configured / Developer Manual Mode` の3種類です。初期値は `Ask Every Time` です。
- real-connect は `/tmp/vpngate-oneclick-runtime/run_openvpn.sh` から OpenVPN をバックグラウンド起動します。
- PID は `/tmp/vpngate-oneclick-runtime/openvpn.pid` で管理します。
- Python wrapper の PID は `/tmp/vpngate-oneclick-runtime/wrapper.pid` で管理します。
- real-connect では MainActor 上で実行パスを先に解決し、バックグラウンド処理にはパス文字列だけを渡します。
- これは Swift Concurrency の actor isolation 違反を避けるためです。
- 機能は維持したまま、監視処理を `VPNConnectionMonitor` へ分離しています。
- background 処理は `Sendable` な context だけを扱い、UI 更新は MainActor に戻して行います。
- Requested country と verified exit country は一致しない場合があります。
- VPN Gate の `CountryShort` は登録国であり、実際の外部IP判定と一致しない場合があります。
- VPN Gate Web 一覧とアプリ一覧は完全一致しない場合があります。アプリは OpenVPN 設定を含む候補だけを表示対象にします。
- Russia / India / Ukraine / Hong Kong / Taiwan / Viet Nam / Thailand なども、CSV 上に OpenVPN 候補があれば表示されます。
- VPN Gate の出口 IP 所在地は `ipinfo.io` など外部 IP 判定サービスに依存するため、表示は近似値です。
- United States は候補数が少ない時があり、外部IP判定では `GB` / `JP` / `KR` などに見える場合があります。
- `Strict Exit Country Mode` を ON にすると、このような candidate は失敗扱いで次候補へ進みます。
- `Strict Exit Country Mode` を OFF にすると、country mismatch を警告付き成功として使えます。
- `Strict Exit Country Mode` で全候補が不一致だった場合は `Failed` になります。
- `Failed` 後に `Current IPv4` / `Exit Country` が通常回線へ戻っても、それは `Connected` を意味しません。
- mismatch 表示は `VPNGATE_RESULT status=connected` の成功時のみ使います。
- Korea / Japan は比較的成功しやすい一方、United States は候補が少なく `Strict Exit Country Mode` ON では失敗しやすいです。
- 候補数が少ない国、特に 1 件しかない国は接続失敗しやすいです。
- `Current IPv4` は `Check IPv4` 実行時と接続成功時に更新します。
- `Disconnect` は PID ファイルを優先し、PID がない場合のみ fallback として `pkill openvpn` を使います。
- 開発版では real-connect 前に runtime 由来プロセスを cleanup し、`1 app = 1 active VPN connection` に制限します。
- cleanup は best-effort です。対象 PID / プロセス / ファイルが存在しない場合は成功扱いです。
- 接続を止めるのは、cleanup 後も runtime 由来の `openvpn` または `vpngate_connect.py` が残っている場合だけです。
- cleanup verification にはタイムアウトがあります。
- verification が不確実またはタイムアウトした場合は warning 扱いで接続を続行します。
- verification で runtime 由来プロセスの残存が明確に確認できた場合だけ接続を止めます。
- `Use Passwordless Sudo if Configured` は `sudo -n` を使います。設定が無い場合はパスワードを聞かず、即失敗します。
- `Developer Manual Mode` は `.ovpn` 生成と実行コマンド表示までで、実接続は行いません。
- `Status: Connected ...` は `VPNGATE_RESULT status=connected` を受け取った場合にだけ表示します。
- `VPNGATE_RESULT status=failed` の後は `Current IPv4` / `Exit Country` が通常回線へ戻っても `Connected mismatch` には戻しません。
- UI 状態は current runtime log の `VPNGATE_RESULT` を優先します。
- 古い runtime log 由来の monitor event は無視します。
- `Initialization Sequence Completed` がある log は、明示的な `VPNGATE_RESULT status=failed` が無い限り成功寄りに扱います。
- heuristic failed は遅延付きの補助判定であり、`VPNGATE_RESULT` より優先しません。
- `build_app.sh` は `.app` を生成し、`AppIcon.icns`、`vpngate_connect.py`、`Info.plist` を bundle に配置します。
- `package_app.sh` は未署名・未公証の `.pkg` を `dist/` に生成します。インストール先は `/Applications/VPNGateOneClick.app` です。
- インストール確認:
  `ls -ld /Applications/VPNGateOneClick.app`
  `open /Applications/VPNGateOneClick.app`
- `install_dependencies.sh` は Homebrew と OpenVPN の準備を補助します。
- 他の Mac では `/opt/homebrew/sbin/openvpn` を前提とします。未導入なら `brew install openvpn` が必要です。
- 初回起動時は Gatekeeper 警告により、右クリックして `開く` が必要になる場合があります。
- 管理者権限が必要です。`Admin Mode` は `Ask Every Time / Use Passwordless Sudo if Configured / Developer Manual Mode` の3種類です。
- Passwordless Sudo は開発機向けで、正式配布では推奨しません。
- 正式版では Developer ID 署名、notarization、privileged helper tool が必要です。
- アプリ経由の前に Python CLI 単体でも切り分けできます。
  - `sudo python3 vpngate_connect.py --country US --top 10 --connect --openvpn-path /opt/homebrew/sbin/openvpn`
  - `sudo python3 vpngate_connect.py --country KR --top 10 --connect --openvpn-path /opt/homebrew/sbin/openvpn`
  - CLI 単体で成功するなら、問題は Swift アプリ経由の引数・環境・runtime script 側です。
  - CLI 単体でも失敗するなら、問題は候補選定・OpenVPN 設定・プロトコル選択・各国サーバー品質側です。

想定コマンド:

```bash
python3 vpngate_connect.py --country JP --top 3 --connect --openvpn-path /opt/homebrew/sbin/openvpn
```

## OpenVPN 探索順

1. App Bundle 内 `Resources/openvpn/openvpn`
2. `/opt/homebrew/sbin/openvpn`
3. `/opt/homebrew/opt/openvpn/sbin/openvpn`
4. `/usr/local/sbin/openvpn`
5. `/usr/local/opt/openvpn/sbin/openvpn`

## OpenVPN 同梱に必要そうな依存関係

既存の `/opt/homebrew/sbin/openvpn` は `../Cellar/openvpn/2.7.4/sbin/openvpn` への symlink でした。  
`otool -L /opt/homebrew/sbin/openvpn` の確認では、少なくとも以下の動的ライブラリ依存が見えています。

- `liblzo2.2.dylib`
- `liblz4.1.dylib`
- `libpkcs11-helper.1.dylib`
- `libssl.3.dylib`
- `libcrypto.3.dylib`
- `libSystem.B.dylib`
- `libresolv.9.dylib`

このため、同梱フェーズでは `openvpn` 本体だけでなく Homebrew 由来の関連 `.dylib` をどう束ねるかを整理する必要があります。

## セキュリティ上の注意

- 認証情報は保存しません。
- VPN Gate にはログ保存ポリシーがあるため、機密通信には向きません。
- IPv6 通信は VPN を通らず外へ出る可能性があります。
- VPN 経由確認は `curl -4 https://ifconfig.me` を優先してください。
- `osascript` 方式は開発初期の暫定実装で、正式配布向けの権限昇格設計ではありません。
- VPN Gate は国によってサーバー数が大きく違います。Japan は比較的安定しやすい一方、US / KR などは時点によって候補が少ない場合があります。

## 制限

- Apple Silicon 前提です。Intel Mac 対応は後回しです。
- 現段階では署名、notarization、DMG 化は未実装です。
- `xcodebuild` はフル Xcode が選択されている前提です。この環境では Command Line Tools が active のため、`xcodebuild -list` / `xcodebuild build` は未確認の可能性があります。
- real-connect 中の `Disconnect` は `osascript` / 管理者権限側の子プロセスまで完全には停止できない可能性があります。
- `Disconnect` が完全でない場合は、OpenVPN 実行中の Terminal / プロセスを手動終了する必要があります。
- `Force Cleanup` は runtime 由来の OpenVPN / wrapper 停止を best-effort で試み、UI を操作可能状態へ戻します。
- 開発版の `Disconnect` は `pkill openvpn` を管理者権限で実行します。
- この方式では、他の OpenVPN 接続もまとめて止める可能性があります。
- real-connect 時の接続プロセス監視は開発版の暫定実装で、`osascript` とログ監視の制限があります。
- 接続確認は OpenVPN ログの `Initialization Sequence Completed` と `curl -4 https://ifconfig.me` の IPv4 変化の両方を見ます。
- 接続失敗時は同じ国の候補を `Top Candidates` の範囲で順に再試行します。
- 候補1件が OpenVPN 内部再試行ループで止まり続けないように、`Candidate Timeout` で1候補あたりの試行時間を制限します。
- KR / US などは TCP / UDP や死活が不安定なため、複数候補を短時間で試す必要があります。
- Disconnect は原則 PID ファイルの対象だけを停止し、PID がない場合のみ fallback として `pkill openvpn` を使います。
- 開発版ではアプリ終了後も OpenVPN プロセスが残る可能性があります。
- 国を切り替える前に `Disconnect` または `Force Cleanup` を使ってください。
- うまく切れない場合は手動で `sudo pkill openvpn` を実行してください。
- それでも wrapper が残る場合は `sudo pkill -f vpngate_connect.py` を最終手段として使ってください。
- `Strict Exit Country Mode` が ON の場合、US のように候補数が少ない国は接続成功前に全候補が弾かれて失敗することがあります。
- Passwordless Sudo は開発機専用です。sudoers 例:
  `youruser ALL=(root) NOPASSWD: /bin/zsh`
- この設定は危険性があり、正式版では推奨しません。
- プロセス管理は正式版で privileged helper tool へ移行予定です。
- このアプリは VPN Gate のボランティアサーバーを使うため、国・速度・死活は時点で変わります。

## 今後の課題

- `Initialization Sequence Completed` を検出して UI 上で接続済み表示に切り替える
- `osascript` ではなく、対象プロセスだけを管理できる privileged helper tool ベースに移行する
- 正式配布向けに署名、公証、DMG 化を組み込む
- `AppIcon.icns` を追加し、正式なアプリアイコンに差し替える

## アイコン案メモ

- 紫系の円形ゲート
- `VPN` の文字を中心に置く抽象アイコン
- ネットワーク線とゲート状の抽象形
- 地球を連想させる円弧と接続線
- 筑波大学を想起させる紫系配色を使うが、公式ロゴや校章とは異なる独自デザイン
