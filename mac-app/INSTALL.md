# VPNGateOneClick インストールマニュアル

## 1. このアプリについて

- VPN Gate の OpenVPN サーバーへ簡単に接続するための macOS メニューバーアプリです。
- VPN Gate はボランティア提供サーバーなので、国・速度・接続可否は時間によって変わります。
- Japan / Korea など候補数が多い国は比較的成功しやすいです。
- United States など候補数が少ない国は失敗することがあります。

## 2. 必要条件

- macOS
- Homebrew
- OpenVPN
- 管理者権限

## 3. Homebrew の確認

```bash
brew --version
```

`brew: command not found` と出る場合は Homebrew が未導入です。

## 4. OpenVPN の準備

まとめて準備する場合:

```bash
chmod +x install_dependencies.sh
./install_dependencies.sh
```

手動で入れる場合:

```bash
brew install openvpn
```

## 5. pkg のインストール

1. `VPNGateOneClick-0.1.0.pkg` をダブルクリックします。
2. インストーラの案内に従って進めます。
3. `/Applications/VPNGateOneClick.app` にインストールされます。

## 6. 起動方法

1. `Applications` フォルダから `VPNGateOneClick.app` を開きます。
2. 初回起動時に Gatekeeper 警告が出た場合は、右クリックして `開く` を選んでください。
3. 接続時は管理者権限が必要です。

## 7. Gatekeeper 警告について

- この配布物は未署名・未公証です。
- 他の Mac では「開発元を確認できません」などの警告が出る場合があります。
- その場合は右クリックして `開く` を使ってください。

## 8. アンインストール

```bash
sudo rm -rf /Applications/VPNGateOneClick.app
```

## 9. トラブル時

VPN が切れない場合:

```bash
sudo pkill openvpn
sudo pkill -f vpngate_connect.py
```

OpenVPN の場所確認:

```bash
which openvpn
```

見つからない場合は `README_APP.md` を参照してください。
