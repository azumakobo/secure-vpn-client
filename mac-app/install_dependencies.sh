#!/bin/bash
set -euo pipefail

detect_openvpn_path() {
  if command -v openvpn >/dev/null 2>&1; then
    command -v openvpn
    return 0
  fi
  if [[ -x /opt/homebrew/sbin/openvpn ]]; then
    echo /opt/homebrew/sbin/openvpn
    return 0
  fi
  if [[ -x /usr/local/sbin/openvpn ]]; then
    echo /usr/local/sbin/openvpn
    return 0
  fi
  return 1
}

if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew is not installed."
  echo "This script can run the official Homebrew installer."
  read -r -p "Continue? [y/N] " reply
  if [[ ! "$reply" =~ ^[Yy]$ ]]; then
    echo "Cancelled."
    exit 1
  fi
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi

if detect_openvpn_path >/dev/null 2>&1; then
  OPENVPN_PATH="$(detect_openvpn_path)"
  echo "OpenVPN installed successfully"
  echo "Detected openvpn path: $OPENVPN_PATH"
  echo "If VPNGateOneClick cannot find OpenVPN, check README_APP.md"
  exit 0
fi

brew install openvpn

if detect_openvpn_path >/dev/null 2>&1; then
  OPENVPN_PATH="$(detect_openvpn_path)"
  echo "OpenVPN installed successfully"
  echo "Detected openvpn path: $OPENVPN_PATH"
  echo "If VPNGateOneClick cannot find OpenVPN, check README_APP.md"
  exit 0
fi

echo "OpenVPN installation finished, but no executable path was detected."
echo "If VPNGateOneClick cannot find OpenVPN, check README_APP.md"
exit 1
