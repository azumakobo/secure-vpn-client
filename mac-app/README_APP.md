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
- そのため初期実装では `.ovpn` 生成までを行い、`--connect` は実行しない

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

- `Connect Japan`
- `Connect United States`
- `Check IPv4`
- `Disconnect`
- `Open Logs Folder`
- `Quit`

## Python エンジン連携

- バンドル内の `Resources/vpngate_connect.py` を呼び出します。
- 出力先は環境変数 `VPNGATE_OUTPUT_BASE_DIR` でリポジトリ直下へ固定します。
- 将来の OpenVPN 同梱に備え、`--openvpn-path` と `VPNGATE_OPENVPN_PATH` を Python 側で受け取れるようにしています。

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

## 制限

- Apple Silicon 前提です。Intel Mac 対応は後回しです。
- 現段階では署名、notarization、DMG 化は未実装です。
- `xcodebuild` はフル Xcode が選択されている前提です。この環境では Command Line Tools が active のため、`xcodebuild -list` / `xcodebuild build` は未確認の可能性があります。
