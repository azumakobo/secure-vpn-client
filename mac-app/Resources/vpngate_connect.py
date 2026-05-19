#!/usr/bin/env python3
import argparse
import base64
import binascii
import csv
import logging
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Iterable, List, Optional, Sequence


API_URL = "https://www.vpngate.net/api/iphone/"
DEFAULT_TOP = 5
REQUEST_TIMEOUT_SECONDS = 20
DEFAULT_CANDIDATE_TIMEOUT_SECONDS = 20
_ACTIVE_OPENVPN_PROCESS: Optional[subprocess.Popen[str]] = None
_ACTIVE_PID_FILE: Optional[Path] = None
_ACTIVE_WRAPPER_PID_FILE: Optional[Path] = None


class VpnGateError(Exception):
    """Raised when a user-facing VPN Gate workflow error occurs."""


@dataclass
class ServerRecord:
    host_name: str
    ip: str
    score: int
    ping: int
    speed: int
    country_long: str
    country_short: str
    num_sessions: int
    uptime: int
    total_users: int
    total_traffic: int
    log_type: str
    operator: str
    message: str
    openvpn_config_b64: str


@dataclass
class RankedServer:
    record: ServerRecord
    openvpn_config_text: str
    supports_udp: bool
    supports_tcp_443: bool
    displayed_protocol: str
    effective_proto: str
    remote_lines: list[str]
    remote_host: str
    remote_port: str


@dataclass
class CountryStats:
    country_short: str
    country_long: str
    total_count: int
    tcp_count: int
    udp_count: int
    best_score: int
    best_ping: int
    best_speed: int


@dataclass
class ConnectResult:
    return_code: int
    reason: str
    connected: bool
    exit_ip: Optional[str]
    verified_country: Optional[str]
    openvpn_pid: Optional[int]
    wrapper_pid: Optional[int]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "VPN Gate公式CSV APIからOpenVPN設定を取得し、"
            ".ovpnファイルを generated/ に保存するCLIです。"
        )
    )
    parser.add_argument("--country", help="対象国コード。例: US, JP")
    parser.add_argument(
        "--list-countries",
        action="store_true",
        help="利用可能な国コード一覧を表示する",
    )
    parser.add_argument(
        "--list-country-stats",
        action="store_true",
        help="国ごとの候補数を表示する",
    )
    parser.add_argument(
        "--top",
        type=int,
        default=DEFAULT_TOP,
        help=f"表示候補数。デフォルトは {DEFAULT_TOP}",
    )
    parser.add_argument(
        "--prefer-tcp-443",
        action="store_true",
        help="TCP 443 を含むOpenVPN設定を優先する",
    )
    parser.add_argument(
        "--prefer-udp",
        action="store_true",
        help="UDP を含むOpenVPN設定を優先する",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="接続せず、候補表示と .ovpn 生成まで行う",
    )
    parser.add_argument(
        "--connect",
        action="store_true",
        help="生成した .ovpn を使って openvpn を実行する",
    )
    parser.add_argument(
        "--openvpn-path",
        help="openvpn 実行ファイルの明示パス。未指定時は PATH から探索する",
    )
    parser.add_argument(
        "--output-base-dir",
        help="generated/ と logs/ を作る出力ベースディレクトリ。未指定時は環境変数またはスクリプト位置を使う",
    )
    parser.add_argument(
        "--candidate-timeout",
        type=int,
        default=DEFAULT_CANDIDATE_TIMEOUT_SECONDS,
        help=f"1候補あたりの openvpn 試行秒数。デフォルトは {DEFAULT_CANDIDATE_TIMEOUT_SECONDS}",
    )
    parser.add_argument(
        "--pid-file",
        help="接続成功時に openvpn PID を保存するファイルパス",
    )
    parser.add_argument(
        "--wrapper-pid-file",
        help="起動中の Python wrapper PID を保存するファイルパス",
    )
    parser.add_argument(
        "--strict-exit-country",
        action="store_true",
        help="接続後の外部IP国判定が requested country と一致しない候補を失敗扱いにして次候補へ進む",
    )
    return parser


def ensure_directories(base_dir: Path) -> tuple[Path, Path]:
    generated_dir = base_dir / "generated"
    logs_dir = base_dir / "logs"
    generated_dir.mkdir(exist_ok=True)
    logs_dir.mkdir(exist_ok=True)
    return generated_dir, logs_dir


def resolve_base_dir(script_path: Path, output_base_dir_arg: Optional[str]) -> Path:
    if output_base_dir_arg:
        return Path(output_base_dir_arg).expanduser().resolve()
    override = os.environ.get("VPNGATE_OUTPUT_BASE_DIR", "").strip()
    if override:
        return Path(override).expanduser().resolve()
    return script_path.resolve().parent


def timestamp() -> str:
    return datetime.now().strftime("%Y%m%d_%H%M%S")


def configure_logging(logs_dir: Path) -> Path:
    log_path = logs_dir / f"run_{timestamp()}.log"
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
        handlers=[
            logging.FileHandler(log_path, encoding="utf-8"),
            logging.StreamHandler(sys.stderr),
        ],
    )
    logging.info("VPN Gate CLI started")
    return log_path


def fetch_api_csv() -> str:
    req = urllib.request.Request(
        API_URL,
        headers={"User-Agent": "vpngate-oneclick-academic-experiment/0.1"},
    )
    try:
        with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            payload = response.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        raise VpnGateError(
            f"VPN Gate APIのHTTP応答が異常です: {exc.code} {exc.reason}"
        ) from exc
    except urllib.error.URLError as exc:
        raise VpnGateError(
            f"VPN Gate APIへ接続できませんでした: {exc.reason}"
        ) from exc

    if not payload.strip():
        raise VpnGateError("VPN Gate APIの応答が空でした。")
    return payload


def iter_csv_lines(payload: str) -> Iterable[str]:
    for raw_line in payload.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("*"):
            continue
        if line == "#":
            continue
        yield line


def parse_server_csv(payload: str) -> List[ServerRecord]:
    lines = list(iter_csv_lines(payload))
    if not lines:
        raise VpnGateError("CSVに有効なデータ行がありませんでした。")

    header = lines[0].lstrip("#")
    reader = csv.DictReader([header, *lines[1:]])
    records: List[ServerRecord] = []

    for row in reader:
        if not row:
            continue
        config_b64 = (row.get("OpenVPN_ConfigData_Base64") or "").strip()
        if not config_b64:
            continue

        records.append(
            ServerRecord(
                host_name=(row.get("HostName") or "").strip(),
                ip=(row.get("IP") or "").strip(),
                score=parse_int(row.get("Score")),
                ping=parse_int(row.get("Ping")),
                speed=parse_int(row.get("Speed")),
                country_long=(row.get("CountryLong") or "").strip(),
                country_short=(row.get("CountryShort") or "").strip().upper(),
                num_sessions=parse_int(row.get("NumVpnSessions")),
                uptime=parse_int(row.get("Uptime")),
                total_users=parse_int(row.get("TotalUsers")),
                total_traffic=parse_int(row.get("TotalTraffic")),
                log_type=(row.get("LogType") or "").strip(),
                operator=(row.get("Operator") or "").strip(),
                message=(row.get("Message") or "").strip(),
                openvpn_config_b64=config_b64,
            )
        )

    if not records:
        raise VpnGateError("OpenVPN設定を含むサーバーがCSV内に見つかりませんでした。")
    return records


def parse_int(value: Optional[str]) -> int:
    try:
        return int((value or "0").strip())
    except ValueError:
        return 0


def normalize_country_identity(country_code: str, country_name: str) -> tuple[str, str]:
    normalized_code = (country_code or "").strip().upper()
    normalized_name = (country_name or "").strip()
    overrides = {
        "US": "United States",
        "KR": "Korea Republic of",
        "RU": "Russian Federation",
        "IN": "India",
        "VN": "Viet Nam",
        "TW": "Taiwan",
        "HK": "Hong Kong",
        "TH": "Thailand",
        "JP": "Japan",
        "UA": "Ukraine",
    }
    if normalized_code in overrides:
        return normalized_code, overrides[normalized_code]
    return normalized_code, normalized_name or normalized_code


def decode_openvpn_config(config_b64: str) -> str:
    try:
        decoded = base64.b64decode(config_b64, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise VpnGateError("OpenVPN設定のBase64デコードに失敗しました。") from exc
    return decoded.decode("utf-8", errors="replace")


def has_sensitive_auth_directive(config_text: str) -> bool:
    for raw_line in config_text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith(";"):
            continue
        if re.match(r"^auth-user-pass(\s+.+)?$", line):
            return True
        if line.lower().startswith("<auth-user-pass>"):
            return True
    return False


def rank_servers(
    records: Sequence[ServerRecord],
    country_code: str,
    prefer_tcp_443: bool,
    prefer_udp: bool,
) -> List[RankedServer]:
    filtered = [r for r in records if r.country_short == country_code]
    if not filtered:
        raise VpnGateError(
            f"国コード {country_code} に一致するOpenVPNサーバーが見つかりませんでした。"
        )

    ranked: List[RankedServer] = []
    for record in filtered:
        config_text = decode_openvpn_config(record.openvpn_config_b64)
        if has_sensitive_auth_directive(config_text):
            logging.warning(
                "Skipped host=%s because config contains auth directives",
                record.host_name,
            )
            continue
        metadata = extract_ovpn_metadata(config_text)
        ranked.append(
            RankedServer(
                record=record,
                openvpn_config_text=config_text,
                supports_udp=bool(metadata["supports_udp"]),
                supports_tcp_443=bool(metadata["supports_tcp_443"]),
                displayed_protocol=str(metadata["displayed_protocol"]),
                effective_proto=str(metadata["effective_proto"]),
                remote_lines=list(metadata["remote_lines"]),
                remote_host=str(metadata["remote_host"]),
                remote_port=str(metadata["remote_port"]),
            )
        )

    if not ranked:
        raise VpnGateError(
            f"国コード {country_code} の候補は見つかりましたが、安全に扱えるOpenVPN設定がありませんでした。"
        )

    def sort_key(item: RankedServer) -> tuple[int, int, int, int]:
        tcp_bonus = 1 if item.supports_tcp_443 else 0
        udp_bonus = 1 if item.supports_udp else 0
        if prefer_tcp_443 and not prefer_udp:
            preference_score = tcp_bonus
        elif prefer_udp and not prefer_tcp_443:
            preference_score = udp_bonus
        else:
            preference_score = tcp_bonus + udp_bonus
        return (
            -preference_score,
            item.record.ping if item.record.ping > 0 else 10**9,
            -item.record.speed,
            -item.record.score,
        )

    return sorted(ranked, key=sort_key)


def list_countries(records: Sequence[ServerRecord]) -> List[tuple[str, str]]:
    mapping = {}
    for record in records:
        if record.country_short and record.country_long:
            code, name = normalize_country_identity(record.country_short, record.country_long)
            mapping[code] = name
    return sorted(mapping.items(), key=lambda item: item[1])


def list_country_stats(
    records: Sequence[ServerRecord],
    prefer_tcp_443: bool = False,
    prefer_udp: bool = False,
) -> List[CountryStats]:
    mapping: dict[str, CountryStats] = {}
    for record in records:
        if not record.country_short or not record.country_long:
            continue
        config_text = decode_openvpn_config(record.openvpn_config_b64)
        supports_tcp, supports_udp = detect_transport_support(config_text)
        code, name = normalize_country_identity(record.country_short, record.country_long)
        stats = mapping.get(code)
        if stats is None:
            stats = CountryStats(
                country_short=code,
                country_long=name,
                total_count=0,
                tcp_count=0,
                udp_count=0,
                best_score=0,
                best_ping=0,
                best_speed=0,
            )
            mapping[code] = stats
        stats.total_count += 1
        if supports_tcp:
            stats.tcp_count += 1
        if supports_udp:
            stats.udp_count += 1
        stats.best_score = max(stats.best_score, record.score)
        stats.best_speed = max(stats.best_speed, record.speed)
        if record.ping > 0:
            stats.best_ping = record.ping if stats.best_ping == 0 else min(stats.best_ping, record.ping)
    return sorted(mapping.values(), key=lambda item: (-item.total_count, item.country_long, item.country_short))


def detect_transport_support(config_text: str) -> tuple[bool, bool]:
    metadata = extract_ovpn_metadata(config_text)
    return bool(metadata["supports_tcp"]), bool(metadata["supports_udp"])


def extract_ovpn_metadata(config_text: str) -> dict[str, object]:
    proto_value = "unknown"
    remote_lines = extract_remote_lines(config_text)
    for raw_line in config_text.splitlines():
        line = raw_line.strip()
        if line.lower().startswith("proto "):
            parts = line.split(maxsplit=1)
            if len(parts) == 2:
                proto_value = parts[1].strip().lower()
                break

    remote_host = ""
    remote_port = ""
    if remote_lines:
        parts = remote_lines[0].split()
        if len(parts) >= 3:
            remote_host = parts[1]
            remote_port = parts[2]

    supports_tcp = proto_value.startswith("tcp")
    supports_tcp_443 = supports_tcp and remote_port == "443"
    supports_udp = proto_value.startswith("udp")
    if proto_value.startswith("tcp"):
        displayed_protocol = "TCP"
    elif proto_value.startswith("udp"):
        displayed_protocol = "UDP"
    else:
        displayed_protocol = proto_value.upper() if proto_value != "unknown" else "OTHER"

    return {
        "effective_proto": proto_value,
        "displayed_protocol": displayed_protocol,
        "remote_lines": remote_lines,
        "remote_host": remote_host,
        "remote_port": remote_port,
        "supports_tcp": supports_tcp,
        "supports_tcp_443": supports_tcp_443,
        "supports_udp": supports_udp,
    }


def protocol_summary(candidate: RankedServer) -> str:
    if candidate.displayed_protocol == "TCP" and candidate.remote_port == "443":
        return "TCP443"
    if candidate.displayed_protocol in {"TCP", "UDP"}:
        return candidate.displayed_protocol
    return candidate.displayed_protocol or "OTHER"


def extract_remote_lines(config_text: str) -> list[str]:
    remote_lines: list[str] = []
    for raw_line in config_text.splitlines():
        line = raw_line.strip()
        if line.lower().startswith("remote "):
            remote_lines.append(line)
    return remote_lines


def fetch_url_text(command: list[str]) -> Optional[str]:
    try:
        completed = subprocess.run(
            command,
            check=False,
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if completed.returncode != 0:
        return None
    text = completed.stdout.strip()
    return text or None


def fetch_exit_ipv4() -> Optional[str]:
    return fetch_url_text(["/usr/bin/curl", "-4", "https://ifconfig.me"])


def fetch_exit_country_code() -> Optional[str]:
    text = fetch_url_text(["/usr/bin/curl", "-4", "https://ipinfo.io/country"])
    return text.upper() if text else None


def write_pid_file(path: Optional[Path], pid: int) -> None:
    if path is None:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"{pid}\n", encoding="utf-8")


def remove_pid_file(path: Optional[Path]) -> None:
    if path is None:
        return
    path.unlink(missing_ok=True)


def sanitize_filename(text: str) -> str:
    return "".join(ch if ch.isalnum() or ch in ("-", "_") else "_" for ch in text)


def patch_openvpn_compat_config(config_text: str) -> str:
    lines = config_text.splitlines()
    normalized = [line.strip().lower() for line in lines]
    has_data_ciphers = any(line.startswith("data-ciphers ") for line in normalized)
    has_data_ciphers_fallback = any(
        line.startswith("data-ciphers-fallback ") for line in normalized
    )

    patched_lines = list(lines)
    if not has_data_ciphers:
        patched_lines.append("data-ciphers DEFAULT:AES-128-CBC")
    if not has_data_ciphers_fallback:
        patched_lines.append("data-ciphers-fallback AES-128-CBC")
    return "\n".join(patched_lines) + "\n"


def build_unique_output_path(generated_dir: Path, stem: str, suffix: str) -> Path:
    output_path = generated_dir / f"{stem}{suffix}"
    counter = 1
    while output_path.exists():
        output_path = generated_dir / f"{stem}_{counter}{suffix}"
        counter += 1
    return output_path


def save_ovpn(server: RankedServer, generated_dir: Path) -> Path:
    stem = (
        f"{sanitize_filename(server.record.country_short)}_"
        f"{sanitize_filename(server.record.host_name)}_"
        f"{timestamp()}"
    )
    output_path = build_unique_output_path(generated_dir, stem, ".ovpn")
    patched_config = patch_openvpn_compat_config(server.openvpn_config_text)
    output_path.write_text(patched_config, encoding="utf-8")
    logging.info(
        "Generated OpenVPN config for host=%s path=%s",
        server.record.host_name,
        output_path,
    )
    return output_path


def print_candidates(candidates: Sequence[RankedServer], top_n: int) -> None:
    print(f"上位 {min(top_n, len(candidates))} 件の候補:")
    for index, candidate in enumerate(candidates[:top_n], start=1):
        transport_label = protocol_summary(candidate)
        remote_lines = extract_remote_lines(candidate.openvpn_config_text)
        print(
            f"{index}. {candidate.record.country_short} {candidate.record.country_long} "
            f"{candidate.record.host_name} "
            f"Ping={candidate.record.ping}ms "
            f"Speed={candidate.record.speed} "
            f"Score={candidate.record.score} "
            f"Proto={transport_label}"
        )
        if remote_lines:
            print(
                f"   effective_proto={candidate.effective_proto} "
                f"remote={' | '.join(remote_lines[:3])}"
            )


def resolve_openvpn_path(openvpn_path_arg: Optional[str]) -> str:
    tried_paths: list[str] = []
    candidates: list[Path] = []

    explicit_path = (openvpn_path_arg or "").strip()
    env_path = os.environ.get("VPNGATE_OPENVPN_PATH", "").strip()
    which_path = shutil.which("openvpn")

    for raw_path in [
        explicit_path,
        env_path,
        which_path or "",
        "/opt/homebrew/sbin/openvpn",
        "/opt/homebrew/opt/openvpn/sbin/openvpn",
        "/usr/local/sbin/openvpn",
        "/usr/local/opt/openvpn/sbin/openvpn",
    ]:
        if not raw_path:
            continue
        candidate = Path(raw_path).expanduser()
        if str(candidate) not in tried_paths:
            tried_paths.append(str(candidate))
            candidates.append(candidate)

    for candidate in candidates:
        if candidate.exists() and os.access(candidate, os.X_OK):
            return str(candidate)

    tried_label = ", ".join(tried_paths) if tried_paths else "(none)"
    raise VpnGateError(
        "openvpn was not found. "
        f"Tried: {tried_label}. "
        "If Homebrew is used on Apple Silicon, pass --openvpn-path /opt/homebrew/sbin/openvpn."
    )


def validate_config_file_access(config_path: Path) -> None:
    if not config_path.exists():
        raise VpnGateError(f"OpenVPN設定ファイルが存在しません: {config_path}")
    if not os.access(config_path, os.R_OK):
        raise VpnGateError(f"OpenVPN設定ファイルを読み取れません: {config_path}")

    stat_result = config_path.stat()
    logging.info(
        "Config file ready path=%s mode=%o size=%s uid=%s gid=%s",
        config_path,
        stat_result.st_mode & 0o777,
        stat_result.st_size,
        stat_result.st_uid,
        stat_result.st_gid,
    )


def connect_openvpn(
    candidate: RankedServer,
    candidate_index: int,
    config_path: Path,
    requested_country_code: str,
    openvpn_path_arg: Optional[str],
    candidate_timeout: int,
    pid_file: Optional[Path],
    wrapper_pid: Optional[int],
    strict_exit_country: bool,
) -> ConnectResult:
    global _ACTIVE_OPENVPN_PROCESS, _ACTIVE_PID_FILE
    openvpn_path = resolve_openvpn_path(openvpn_path_arg)
    validate_config_file_access(config_path)
    logging.info("openvpn_path=%s", openvpn_path)
    logging.info("Launching openvpn_path=%s config=%s", openvpn_path, config_path)
    process = subprocess.Popen(
        [
            openvpn_path,
            "--config",
            str(config_path),
            "--connect-retry-max",
            "1",
            "--connect-timeout",
            "8",
            "--server-poll-timeout",
            "8",
            "--resolv-retry",
            "1",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )
    _ACTIVE_OPENVPN_PROCESS = process
    _ACTIVE_PID_FILE = pid_file
    output_lines: list[str] = []
    connected = False
    exit_ip: Optional[str] = None
    verified_country: Optional[str] = None
    openvpn_pid: Optional[int] = None
    start_time = time.monotonic()
    assert process.stdout is not None

    try:
        while True:
            line = process.stdout.readline()
            if line:
                sys.stdout.write(line)
                sys.stdout.flush()
                output_lines.append(line)
                if len(output_lines) > 400:
                    output_lines = output_lines[-400:]
                if (not connected) and "Initialization Sequence Completed" in line:
                    connected = True
                    openvpn_pid = process.pid
                    write_pid_file(pid_file, openvpn_pid)
                    exit_ip = fetch_exit_ipv4()
                    verified_country = fetch_exit_country_code()
                    if strict_exit_country and verified_country != requested_country_code:
                        mismatch_line = (
                            f"candidate {candidate_index} connected but exit country mismatch: "
                            f"requested={requested_country_code} verified={verified_country or 'UNKNOWN'}; "
                            "trying next candidate\n"
                        )
                        sys.stdout.write(mismatch_line)
                        sys.stdout.flush()
                        logging.warning(mismatch_line.strip())
                        result_line = (
                            "VPNGATE_RESULT "
                            "status=candidate_mismatch "
                            f"country={requested_country_code} "
                            f"verified_country={verified_country or ''} "
                            f"candidate={candidate_index} "
                            "action=retry\n"
                        )
                        sys.stdout.write(result_line)
                        sys.stdout.flush()
                        logging.warning(result_line.strip())
                        process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait(timeout=10)
                        remove_pid_file(pid_file)
                        return ConnectResult(
                            return_code=0,
                            reason=(
                                f"exit country mismatch: requested {requested_country_code}, "
                                f"verified {verified_country or 'UNKNOWN'}"
                            ),
                            connected=False,
                            exit_ip=exit_ip,
                            verified_country=verified_country,
                            openvpn_pid=None,
                            wrapper_pid=wrapper_pid,
                        )
                    remote_value = f"{candidate.remote_host}:{candidate.remote_port}" if candidate.remote_host else ""
                    result_line = (
                        "VPNGATE_RESULT "
                        f"status=connected "
                        f"country={requested_country_code} "
                        f"verified_country={verified_country or ''} "
                        f"ip={exit_ip or ''} "
                        f"host={candidate.record.host_name} "
                        f"remote={remote_value} "
                        f"openvpn_pid={openvpn_pid or 0} "
                        f"wrapper_pid={wrapper_pid or 0}\n"
                    )
                    sys.stdout.write(result_line)
                    sys.stdout.flush()
                    logging.info(result_line.strip())
                continue

            return_code = process.poll()
            if return_code is not None:
                reason = summarize_openvpn_failure("".join(output_lines), return_code)
                remove_pid_file(pid_file)
                return ConnectResult(
                    return_code=return_code,
                    reason=reason,
                    connected=connected,
                    exit_ip=exit_ip,
                    verified_country=verified_country,
                    openvpn_pid=openvpn_pid,
                    wrapper_pid=wrapper_pid,
                )

            if (not connected) and (time.monotonic() - start_time) > candidate_timeout:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
                if pid_file and pid_file.exists():
                    pid_file.unlink(missing_ok=True)
                return ConnectResult(
                    return_code=-9,
                    reason=f"timeout after {candidate_timeout}s",
                    connected=False,
                    exit_ip=None,
                    verified_country=None,
                    openvpn_pid=None,
                    wrapper_pid=wrapper_pid,
                )

            time.sleep(0.2)
    finally:
        _ACTIVE_OPENVPN_PROCESS = None
        _ACTIVE_PID_FILE = None


def connect_with_failover(
    candidates: Sequence[RankedServer],
    generated_dir: Path,
    requested_country_code: str,
    openvpn_path_arg: Optional[str],
    candidate_timeout: int,
    pid_file: Optional[Path],
    wrapper_pid: Optional[int],
    strict_exit_country: bool,
    initial_config: Optional[tuple[RankedServer, Path]] = None,
) -> tuple[Path, int]:
    last_error: Optional[VpnGateError] = None
    last_reason = "unknown error"
    last_verified_country: Optional[str] = None
    saw_strict_mismatch = False
    initial_host = initial_config[0].record.host_name if initial_config else None
    selected_candidates = list(candidates)
    openvpn_path = resolve_openvpn_path(openvpn_path_arg)
    for index, candidate in enumerate(selected_candidates, start=1):
        if initial_config and candidate.record.host_name == initial_host:
            config_path = initial_config[1]
        else:
            config_path = save_ovpn(candidate, generated_dir)
        remote_lines = extract_remote_lines(candidate.openvpn_config_text)
        logging.info(
            "Trying candidate index=%s countryCode=%s countryName=%s hostName=%s ip=%s ping=%s speed=%s score=%s displayed_protocol=%s effective_proto=%s remote_host=%s remote_port=%s ovpn=%s openvpn_path=%s timeout_seconds=%s remote=%s",
            index,
            candidate.record.country_short,
            candidate.record.country_long,
            candidate.record.host_name,
            candidate.record.ip,
            candidate.record.ping,
            candidate.record.speed,
            candidate.record.score,
            protocol_summary(candidate),
            candidate.effective_proto,
            candidate.remote_host,
            candidate.remote_port,
            config_path,
            openvpn_path,
            candidate_timeout,
            " | ".join(remote_lines) if remote_lines else "(none)",
        )
        try:
            result = connect_openvpn(
                candidate,
                index,
                config_path,
                requested_country_code,
                openvpn_path,
                candidate_timeout,
                pid_file,
                wrapper_pid,
                strict_exit_country,
            )
        except VpnGateError as exc:
            last_error = exc
            logging.warning(
                "candidate %s failed: %s (host=%s)",
                index,
                exc,
                candidate.record.host_name,
            )
            continue
        if result.connected:
            return config_path, result.return_code
        last_reason = result.reason
        if result.verified_country:
            last_verified_country = result.verified_country
        if result.reason.startswith("exit country mismatch:"):
            saw_strict_mismatch = True
        logging.warning(
            "candidate %s failed: %s (host=%s)",
            index,
            result.reason,
            candidate.record.host_name,
        )
        if result.reason.startswith("timeout after "):
            logging.warning(
                "candidate %s failed: timeout after %ss; moving to next candidate",
                index,
                candidate_timeout,
            )
    if last_error:
        raise last_error
    country_name = selected_candidates[0].record.country_long if selected_candidates else "unknown"
    country_short = requested_country_code if selected_candidates else ""
    if strict_exit_country and (saw_strict_mismatch or last_verified_country):
        failure_reason = f"no verified {requested_country_code} exit found"
        result_line = (
            "VPNGATE_RESULT "
            f"status=failed country={country_short} "
            f"tried={len(selected_candidates)} "
            f"verified_country={last_verified_country} "
            f"reason=\"{failure_reason}\"\n"
        )
        sys.stdout.write(result_line)
        sys.stdout.flush()
        logging.error(result_line.strip())
        raise VpnGateError(
            f"Failed: no verified {requested_country_code} exit found. "
            f"Tried {len(selected_candidates)} candidates. "
            f"Last exit country: {last_verified_country}. "
            "Try disabling Strict Exit Country Mode or choose another country."
        )
    result_line = (
        "VPNGATE_RESULT "
        f"status=failed country={country_short} "
        f"tried={len(selected_candidates)} reason=\"all {country_name} candidates failed\"\n"
    )
    sys.stdout.write(result_line)
    sys.stdout.flush()
    logging.error(result_line.strip())
    raise VpnGateError(
        f"Failed: all {country_name} candidates failed. "
        f"Tried {len(selected_candidates)} candidates. "
        f"Last reason: {last_reason}. Try Refresh Server List."
    )


def summarize_openvpn_failure(output_text: str, return_code: int) -> str:
    lower_text = output_text.lower()
    if "error opening configuration file" in lower_text:
        return "config open error"
    if "connection refused" in lower_text:
        return "connection refused"
    if "tls error" in lower_text:
        return "TLS error"
    if "auth_failed" in lower_text or "authentication failed" in lower_text:
        return "AUTH_FAILED"
    if "timeout" in lower_text or "inactivity timeout" in lower_text:
        return "timeout"
    if "cannot ioctl tunsetiff" in lower_text or "route: writing to routing socket" in lower_text:
        return "route / tun error"
    if "options error" in lower_text:
        return "options error"
    if "unknown/unsupported protocol" in lower_text:
        return "unknown error"
    return f"OpenVPN exited code={return_code}"


def handle_termination_signal(signum: int, _frame: object) -> None:
    global _ACTIVE_OPENVPN_PROCESS, _ACTIVE_PID_FILE, _ACTIVE_WRAPPER_PID_FILE
    logging.warning("Received signal=%s", signum)
    if _ACTIVE_OPENVPN_PROCESS and _ACTIVE_OPENVPN_PROCESS.poll() is None:
        _ACTIVE_OPENVPN_PROCESS.terminate()
        try:
            _ACTIVE_OPENVPN_PROCESS.wait(timeout=10)
        except subprocess.TimeoutExpired:
            _ACTIVE_OPENVPN_PROCESS.kill()
    if _ACTIVE_PID_FILE and _ACTIVE_PID_FILE.exists():
        _ACTIVE_PID_FILE.unlink(missing_ok=True)
    if _ACTIVE_WRAPPER_PID_FILE and _ACTIVE_WRAPPER_PID_FILE.exists():
        _ACTIVE_WRAPPER_PID_FILE.unlink(missing_ok=True)
    raise SystemExit(128 + signum)


def validate_args(args: argparse.Namespace) -> None:
    if args.prefer_tcp_443 and args.prefer_udp:
        raise VpnGateError("--prefer-tcp-443 と --prefer-udp は同時指定できません。")
    if args.top <= 0:
        raise VpnGateError("--top には 1 以上の整数を指定してください。")
    if args.candidate_timeout <= 0:
        raise VpnGateError("--candidate-timeout には 1 以上の整数を指定してください。")
    if not args.list_countries and not args.list_country_stats and not args.country:
        raise VpnGateError("--country か --list-countries か --list-country-stats のいずれかを指定してください。")
    if args.connect and args.list_countries:
        raise VpnGateError("--list-countries と --connect は同時指定できません。")
    if args.connect and args.list_country_stats:
        raise VpnGateError("--list-country-stats と --connect は同時指定できません。")


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()

    try:
        signal.signal(signal.SIGTERM, handle_termination_signal)
        signal.signal(signal.SIGINT, handle_termination_signal)
        validate_args(args)
        wrapper_pid_file = Path(args.wrapper_pid_file).expanduser() if args.wrapper_pid_file else None
        global _ACTIVE_WRAPPER_PID_FILE
        _ACTIVE_WRAPPER_PID_FILE = wrapper_pid_file
        write_pid_file(wrapper_pid_file, os.getpid())
        base_dir = resolve_base_dir(Path(__file__), args.output_base_dir)
        generated_dir, logs_dir = ensure_directories(base_dir)
        log_path = configure_logging(logs_dir)

        payload = fetch_api_csv()
        records = parse_server_csv(payload)

        if args.list_countries:
            for code, name in list_countries(records):
                print(f"{code}\t{name}")
            print(f"\nログ: {log_path}")
            return 0

        if args.list_country_stats:
            for item in list_country_stats(
                records,
                prefer_tcp_443=args.prefer_tcp_443,
                prefer_udp=args.prefer_udp,
            ):
                print(
                    f"{item.country_short}\t{item.country_long}\t"
                    f"{item.total_count}\t{item.tcp_count}\t{item.udp_count}\t"
                    f"{item.best_score}\t{item.best_ping}\t{item.best_speed}"
                )
            print(f"\nログ: {log_path}")
            return 0

        country_code = args.country.strip().upper()
        candidates = rank_servers(
            records=records,
            country_code=country_code,
            prefer_tcp_443=args.prefer_tcp_443,
            prefer_udp=args.prefer_udp,
        )
        print_candidates(candidates, args.top)
        logging.info(
            "country=%s listedCandidates=%s topCandidates=%s triedCandidates=%s preferTCP443=%s preferUDP=%s",
            country_code,
            len(candidates),
            args.top,
            min(len(candidates), args.top),
            args.prefer_tcp_443,
            args.prefer_udp,
        )

        best_candidate = candidates[0]
        output_path = save_ovpn(best_candidate, generated_dir)
        print(f"\n生成した .ovpn: {output_path}")

        if args.connect:
            print("openvpn を実行します。必要に応じて sudo を使用してください。")
            pid_file = Path(args.pid_file).expanduser() if args.pid_file else None
            _, return_code = connect_with_failover(
                candidates[: args.top],
                generated_dir,
                country_code,
                args.openvpn_path,
                args.candidate_timeout,
                pid_file,
                os.getpid(),
                args.strict_exit_country,
                initial_config=(best_candidate, output_path),
            )
            if return_code != 0:
                raise VpnGateError("openvpn の実行に失敗しました。別候補で再試行してください。")
            print("openvpn の実行が正常終了しました。")
        else:
            print("\n接続は実行していません。デフォルト動作は dry-run 相当です。")

        print(f"ログ: {log_path}")
        return 0
    except VpnGateError as exc:
        print(f"エラー: {exc}", file=sys.stderr)
        logging.error("VPN Gate workflow failed: %s", exc)
        return 1
    except KeyboardInterrupt:
        print("中断されました。", file=sys.stderr)
        logging.warning("Interrupted by user")
        return 130
    finally:
        remove_pid_file(_ACTIVE_WRAPPER_PID_FILE)


if __name__ == "__main__":
    raise SystemExit(main())
