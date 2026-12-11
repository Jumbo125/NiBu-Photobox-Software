# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 Andreas Rottmann
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
python_server.py — lokaler Tool-Server (Windows + Linux) für:
  - GET  /            -> Text "OK"
  - GET  /ping        -> JSON Healthcheck: {"ok": true}
  - GET  /runtime     -> kleine Debug-Infos (PID, CWD, ...)

  - GET  /pick        -> startet filepicker_core.py (GUI) und gibt Pfad zurück
  - GET  /pickUpload  -> Filepicker + Copy nach <caddyWebroot>/uploads (+subdir), gibt JSON-Metadaten zurück
  - GET  /openfolder  -> öffnet Ordner im Explorer/Finder/Dateimanager (legt ihn bei Bedarf an)

  - POST /closebrowser -> (Key geschützt) beendet den Browser-Prozess, der den Request ausgelöst hat

  - GET  /printers             -> listet Drucker (Logik in printer_core.py)
  - POST /printers/default     -> setzt Default-Drucker
  - POST /printers/dialog      -> öffnet Drucker-GUI / Eigenschaften / Preferences

  - POST /print/default        -> (Key geschützt) druckt Bild auf Standarddrucker (Standardeinstellungen)
                                 + erhöht active_event.print_counter in event_file nach erfolgreichem Queueing

NEU (Service-Wrapper für deine Server.exe via service_core.py):
  - GET  /service/status?exe=...&api_key=...
  - POST /service/start    { "exe":"...", "api_key":"..." }
  - POST /service/stop     { "exe":"...", "api_key":"..." }
  - POST /service/restart  { "exe":"...", "api_key":"..." }

NEU (Renderer / Collage):
  - POST /greenwall/profile     (lokal, OHNE API-Key)  { "reference_image_path": "C:/.../ref.jpg" }

  - POST /render/collage        (Key geschützt)

NEU (Renderer / Session Snapshot):
  - POST /render_from_session   (Key geschützt)  { "session_folder": "..." }

NEU (Preview: liefert gerendertes Bild binär aus session.json):
  - GET  /preview/session?api_key=...&session_folder=...   (Key geschützt)
    -> liefert image/jpeg oder image/png, wenn session.json: render.return_image == true
    -> sonst JSON: {ok:false,error:"missing_setting",...}

NEU (DNP Detect + Info, absichtlich OHNE API-Key):
  - GET  /dnp/info?printer=...&model=...
  - POST /dnp/info  { "printer":"...", "model":"..." }
    -> führt detect aus; falls kein Drucker gefunden wird: fail JSON
    -> falls gefunden: führt intern info gegen den gefundenen device path aus und gibt das JSON zurück
    {
        "message": "succes",
        "Printermodel": "QW410",
        "status": "Idle",
        "Remaining prints": 15,
        "Media": "6x4",
        "Free buffer": 1
    }

NEU (Python-Server selbst sauber beenden):
  - POST /shutdown         { "api_key":"..." }  oder Header X-Api-Key

Absicherung:
  - api_key aus Request muss == AuthKey aus server_config.json (neben python_server.py)
  - AUSNAHME: /dnp/info ist lokal erreichbar und benötigt absichtlich keinen API-Key
"""

import io
import json
import logging
from logging.handlers import RotatingFileHandler
import mimetypes
import os
import platform
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, Optional, Tuple
from urllib.parse import parse_qs, urlparse

# -----------------------------
# Konfiguration (Host/Port)
# -----------------------------
HOST = "127.0.0.1"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8053

HERE = os.path.dirname(os.path.abspath(__file__))
CORE = os.path.join(HERE, "filepicker_core.py")
SERVER_CFG_PATH = os.path.join(HERE, "server_config.json")

# -----------------------------
# Zentrales Logging
# -----------------------------
LOG_DIR = os.path.join(HERE, "logs")
LOG_PATH = os.path.join(LOG_DIR, "python_server.log")
LOG_MAX_BYTES = 2 * 1024 * 1024
LOG_BACKUP_COUNT = 5

_SECRET_LOG_KEYS = {
    "api_key", "apikey", "authkey", "auth_key", "x-api-key",
    "authorization", "password", "passwd", "secret", "token",
}


def _setup_logger() -> logging.Logger:
    logger = logging.getLogger("python_server")
    logger.setLevel(logging.INFO)
    logger.propagate = False

    if logger.handlers:
        return logger

    try:
        os.makedirs(LOG_DIR, exist_ok=True)
        handler = RotatingFileHandler(
            LOG_PATH,
            maxBytes=LOG_MAX_BYTES,
            backupCount=LOG_BACKUP_COUNT,
            encoding="utf-8",
        )
        handler.setLevel(logging.INFO)
        handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))
        logger.addHandler(handler)
    except Exception:
        logger.addHandler(logging.NullHandler())

    return logger


LOGGER = _setup_logger()


def _log_sanitize(value: Any, depth: int = 0) -> Any:
    """Macht Logdaten JSON-sicher und maskiert Secrets/API-Keys."""
    if depth > 5:
        return "..."

    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            key = str(k)
            if key.lower() in _SECRET_LOG_KEYS:
                out[key] = "***"
            else:
                out[key] = _log_sanitize(v, depth + 1)
        return out

    if isinstance(value, (list, tuple, set)):
        return [_log_sanitize(v, depth + 1) for v in list(value)[:50]]

    if isinstance(value, Path):
        return str(value)

    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")[:2000]

    if isinstance(value, str):
        value = re.sub(r"(?i)(api_key=)[^&\s]+", r"\1***", value)
        value = re.sub(r"(?i)(x-api-key[:=]\s*)[^&\s]+", r"\1***", value)
        return value[:4000]

    try:
        json.dumps(value)
        return value
    except Exception:
        return str(value)[:2000]


def log_event(level: int, event: str, message: str = "", **data: Any) -> None:
    """Schreibt eine strukturierte Logzeile. Wirft nie Exceptions."""
    try:
        payload = {
            "event": event,
            "message": message,
            **data,
        }
        LOGGER.log(level, json.dumps(_log_sanitize(payload), ensure_ascii=False, sort_keys=True))
    except Exception:
        pass


def log_warning(event: str, message: str = "", **data: Any) -> None:
    log_event(logging.WARNING, event, message, **data)


def log_error(event: str, message: str = "", **data: Any) -> None:
    log_event(logging.ERROR, event, message, **data)


def _handler_log_context(handler: Optional[BaseHTTPRequestHandler] = None) -> Dict[str, Any]:
    if handler is None:
        return {}
    try:
        return {
            "method": getattr(handler, "command", ""),
            "path": getattr(handler, "path", ""),
            "client": "%s:%s" % (handler.client_address[0], handler.client_address[1]) if getattr(handler, "client_address", None) else "",
        }
    except Exception:
        return {}

# -----------------------------
# Debug-Schalter (gezielt Aktionen überspringen)
# -----------------------------
# True  = Aktion wird absichtlich NICHT ausgeführt
# False = normales Verhalten
DEBUG_SKIP_RENDER = False
DEBUG_SKIP_PRINT = False
DEBUG_SKIP_PRINT_COUNTER = False
DEBUG_SKIP_SERVICE_ACTIONS = False
DEBUG_SKIP_CLOSE_BROWSER = False
DEBUG_SKIP_OPENFOLDER = False
DEBUG_SKIP_FILEPICKER = False
DEBUG_SKIP_DNP_INFO = False


# -----------------------------
# OpenFolder ausgelagert
# -----------------------------
try:
    from open_folder import openfolder_endpoint as _openfolder_endpoint
    from open_folder import DEFAULT_COOLDOWN_SEC as _OPEN_DEFAULT_COOLDOWN
except Exception as e:
    _OPENFOLDER_IMPORT_ERROR = str(e)
    _openfolder_endpoint = None
    _OPEN_DEFAULT_COOLDOWN = 2.0
else:
    _OPENFOLDER_IMPORT_ERROR = ""

# -----------------------------
# CloseBrowser ausgelagert
# -----------------------------
try:
    from close_browser import close_browser_from_request as _close_browser_from_request
except Exception as e:
    _CLOSEBROWSER_IMPORT_ERROR = str(e)
    _close_browser_from_request = None
else:
    _CLOSEBROWSER_IMPORT_ERROR = ""

# -----------------------------
# Autostart / Task-Planer ausgelagert
# -----------------------------
try:
    import autostart_win as _autostart_win
except Exception as e:
    _AUTOSTART_WIN_IMPORT_ERROR = str(e)
    _autostart_win = None
else:
    _AUTOSTART_WIN_IMPORT_ERROR = ""

try:
    import autostart_linux as _autostart_linux
except Exception as e:
    _AUTOSTART_LINUX_IMPORT_ERROR = str(e)
    _autostart_linux = None
else:
    _AUTOSTART_LINUX_IMPORT_ERROR = ""

try:
    import task_planer_service_win as _task_planer_service_win
except Exception as e:
    _TASK_PLANER_SERVICE_WIN_IMPORT_ERROR = str(e)
    _task_planer_service_win = None
else:
    _TASK_PLANER_SERVICE_WIN_IMPORT_ERROR = ""

try:
    import systemmd_linux as _systemmd_linux
except Exception as e:
    _SYSTEMMD_LINUX_IMPORT_ERROR = str(e)
    _systemmd_linux = None
else:
    _SYSTEMMD_LINUX_IMPORT_ERROR = ""

# -----------------------------
# Pi Pico (ToF-Präsenz-Pretrigger) import
# -----------------------------
try:
    from pi_pico_core import get_status as _pi_pico_get_status
    from pi_pico_core import start_pico_listener as _pi_pico_start_listener
    from pi_pico_core import set_tof_enabled as _pi_pico_set_tof_enabled
    from pi_pico_core import set_coin_enabled as _pi_pico_set_coin_enabled
    from pi_pico_core import set_capture_active as _pi_pico_set_capture_active
except Exception as e:
    _PI_PICO_IMPORT_ERROR = str(e)
    _pi_pico_get_status = None
    _pi_pico_start_listener = None
    _pi_pico_set_tof_enabled = None
    _pi_pico_set_coin_enabled = None
    _pi_pico_set_capture_active = None
else:
    _PI_PICO_IMPORT_ERROR = ""

# -----------------------------
# Externer PC (Pico-Identify) import
# -----------------------------
try:
    from identify_external_pc_core import list_identify as _external_pc_list_identify
    from identify_external_pc_core import check_identify as _external_pc_check_identify
except Exception as e:
    _EXTERNAL_PC_IMPORT_ERROR = str(e)
    _external_pc_list_identify = None
    _external_pc_check_identify = None
else:
    _EXTERNAL_PC_IMPORT_ERROR = ""

# -----------------------------
# Credit (Münzprüfer-Guthaben) import
# -----------------------------
try:
    from credit_core import get_credit_cent as _credit_get_cent
    from credit_core import load_credit as _credit_load
    from credit_core import spend_credit as _credit_spend
except Exception as e:
    _CREDIT_IMPORT_ERROR = str(e)
    _credit_get_cent = None
    _credit_load = None
    _credit_spend = None
else:
    _CREDIT_IMPORT_ERROR = ""

# -----------------------------
# Service core
# -----------------------------
try:
    from service_core import (
        get_service_status,
        load_server_config,
        restart_service,
        start_service,
        stop_service,
        validate_api_key,
    )
except Exception as e:
    _SERVICE_IMPORT_ERROR = str(e)
    load_server_config = None
    validate_api_key = None
    get_service_status = None
    start_service = None
    stop_service = None
    restart_service = None
else:
    _SERVICE_IMPORT_ERROR = ""

# -----------------------------
# Printer-Core import
# -----------------------------
try:
    from printer_core import (
        bump_print_counter,
        list_printers,
        open_printer_gui,
        print_image,
        set_default_printer,
    )
except Exception as e:
    _PRINTER_IMPORT_ERROR = str(e)
    list_printers = None
    set_default_printer = None
    open_printer_gui = None
    print_image = None
    bump_print_counter = None
else:
    _PRINTER_IMPORT_ERROR = ""

# -----------------------------
# Render-Core import
# -----------------------------
try:
    from render_core import get_booth_root, render_collage_api, render_from_session
except Exception as e:
    _RENDER_IMPORT_ERROR = str(e)
    render_collage_api = None
    render_from_session = None
    get_booth_root = None
else:
    _RENDER_IMPORT_ERROR = ""

# -----------------------------
# Greenwall profile import
# -----------------------------
try:
    from greenwall_profile import create_greenwall_profile_from_path, get_default_profile_dir
except Exception as e:
    _GREENWALL_PROFILE_IMPORT_ERROR = str(e)
    create_greenwall_profile_from_path = None
    get_default_profile_dir = None
else:
    _GREENWALL_PROFILE_IMPORT_ERROR = ""

# -----------------------------
# Webapi (ehemals booth/api/*.php) import
# -----------------------------
try:
    from webapi import routes as webapi_routes
    from webapi.multipart import parse_multipart as webapi_parse_multipart
except Exception as e:
    _WEBAPI_IMPORT_ERROR = str(e)
    webapi_routes = None
    webapi_parse_multipart = None
else:
    _WEBAPI_IMPORT_ERROR = ""

# -----------------------------
# DNP import
# -----------------------------
try:
    from common_dnp import DnpProtocolClient, format_status
    from main_dnp import CliOptions, create_transport, detect_printer, resolve_printer_model
    from windows_dnp import WindowsUsbVidPidCatalog
except Exception as e:
    _DNP_IMPORT_ERROR = str(e)
    CliOptions = None
    create_transport = None
    detect_printer = None
    resolve_printer_model = None
    DnpProtocolClient = None
    format_status = None
else:
    _DNP_IMPORT_ERROR = ""

# server_config.json einmal laden (AuthKey, args, port, ...)
_SERVER_CFG = None
_SERVER_CFG_ERR = ""
if load_server_config is not None:
    _cfg_res = load_server_config(SERVER_CFG_PATH)
    if _cfg_res.get("ok"):
        _SERVER_CFG = _cfg_res.get("config")
    else:
        _SERVER_CFG_ERR = json.dumps(_cfg_res, ensure_ascii=False)
else:
    _SERVER_CFG_ERR = _SERVICE_IMPORT_ERROR or "service_core_import_failed"

# Locks
_RENDER_LOCK = threading.Lock()
_PRINT_LOCK = threading.Lock()
_DNP_LOCK = threading.Lock()
_DNP_LAST_INFO_TS = 0.0
_DNP_DEFAULT_MIN_INTERVAL_SEC = 60.0
_STARTUP_JSON_CHECKS = {"ok": False, "checks": {}}

for _name, _err in (
    ("open_folder", _OPENFOLDER_IMPORT_ERROR),
    ("close_browser", _CLOSEBROWSER_IMPORT_ERROR),
    ("autostart_win", _AUTOSTART_WIN_IMPORT_ERROR),
    ("autostart_linux", _AUTOSTART_LINUX_IMPORT_ERROR),
    ("task_planer_service_win", _TASK_PLANER_SERVICE_WIN_IMPORT_ERROR),
    ("systemmd_linux", _SYSTEMMD_LINUX_IMPORT_ERROR),
    ("service_core", _SERVICE_IMPORT_ERROR),
    ("printer_core", _PRINTER_IMPORT_ERROR),
    ("render_core", _RENDER_IMPORT_ERROR),
    ("greenwall_profile", _GREENWALL_PROFILE_IMPORT_ERROR),
    ("dnp", _DNP_IMPORT_ERROR),
):
    if _err:
        log_warning("module_import_problem", "Optional/required module import problem", module=_name, error=_err)

# -----------------------------
# Webroot / uploads helpers
# -----------------------------
def _pb_deep_get(d, path, default=None):
    try:
        cur = d
        for k in str(path).split("."):
            if not isinstance(cur, dict) or k not in cur:
                return default
            cur = cur[k]
        return cur
    except Exception:
        return default


def _pb_load_json(path):
    try:
        if not path or not os.path.isfile(path):
            return {}
        with open(path, "r", encoding="utf-8-sig") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception as e:
        log_warning("json_load_failed", "Could not load JSON file", path=path, error=str(e))
        return {}


def _pb_get_caddy_webroot():
    """Liest caddyWebroot aus server_config.json und gibt einen absoluten Path zurück."""
    cfg = globals().get("_SERVER_CFG") if isinstance(globals().get("_SERVER_CFG"), dict) else None
    if cfg is None:
        cfg = _pb_load_json(globals().get("SERVER_CFG_PATH", "")) or {}

    val = (
        cfg.get("caddyWebroot")
        or _pb_deep_get(cfg, "caddyWebroot")
        or _pb_deep_get(cfg, "paths.caddyWebroot")
        or _pb_deep_get(cfg, "caddy.webroot")
        or _pb_deep_get(cfg, "webroot")
    )
    if not val:
        return None

    p = Path(str(val)).expanduser()
    if not p.is_absolute():
        here = Path(globals().get("HERE", os.getcwd()))
        p = (here / p).resolve()
    return p


_SUBDIR_RE = re.compile(r"^[A-Za-z0-9._\-/]+$")


def _pb_sanitize_subdir(subdir):
    """Sanitizes optional subdir to prevent traversal. Returns POSIX-like path without leading slash."""
    if not subdir:
        return ""
    s = str(subdir).strip().replace("\\", "/")
    if not s or s.startswith("/"):
        return ""
    if not _SUBDIR_RE.match(s):
        return ""
    parts = []
    for part in s.split("/"):
        part = part.strip()
        if not part or part in (".", ".."):
            continue
        if re.match(r"^[A-Za-z0-9._-]+$", part):
            parts.append(part)
    return "/".join(parts)


def _pb_safe_filename(name, max_len=120):
    name = (name or "").strip()
    if not name:
        return "file"
    name = os.path.basename(name)
    name = re.sub(r"[^A-Za-z0-9._-]+", "_", name)
    name = name.strip("._-") or "file"
    return name[:max_len]


def _pb_make_dest_name(src):
    src = Path(str(src))
    stem = _pb_safe_filename(src.stem)
    ext = src.suffix.lower()
    ts = datetime.now().strftime("%Y%m%d_%H%M%S")
    rnd = secrets.token_hex(2)
    return f"{stem}_{ts}_{rnd}{ext}"


def _pb_file_dates(p):
    try:
        st = Path(str(p)).stat()
        mtime = datetime.fromtimestamp(st.st_mtime).isoformat(timespec="seconds")
        ctime = datetime.fromtimestamp(st.st_ctime).isoformat(timespec="seconds")
        return {"modified_at": mtime, "created_at": ctime}
    except Exception:
        return {"modified_at": None, "created_at": None}


# -----------------------------
# One-instance-safe: Port-Check
# -----------------------------
def is_port_in_use(host: str, port: int, timeout: float = 0.25) -> bool:
    """True wenn auf host:port schon jemand lauscht."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            return s.connect_ex((host, port)) == 0
    except Exception:
        return False


# Wenn Port belegt: sofort exit (one-instance-safe)
if is_port_in_use(HOST, PORT):
    log_warning("one_instance_port_in_use", "Server already running on configured port", host=HOST, port=PORT)
    print(f"[one-instance] Server already running on http://{HOST}:{PORT} -> exit")
    sys.exit(0)


# -----------------------------
# Helpers
# -----------------------------
def json_bytes(obj: Any) -> bytes:
    return json.dumps(obj, ensure_ascii=False).encode("utf-8")


def run_cmd(args, timeout: int = 8) -> Dict[str, Any]:
    try:
        p = subprocess.run(
            args,
            capture_output=True,
            text=False,
            timeout=timeout,
            shell=False,
        )
        out = (p.stdout or b"").decode("utf-8", errors="replace").strip()
        err = (p.stderr or b"").decode("utf-8", errors="replace").strip()

        result = {
            "ok": (p.returncode == 0),
            "rc": p.returncode,
            "out": out,
            "err": err,
            "cmd": args,
        }
        if not result.get("ok"):
            log_warning("run_cmd_failed", "Subprocess returned non-zero exit code", result=result)
        return result
    except subprocess.TimeoutExpired:
        result = {"ok": False, "rc": -1, "error": "timeout", "timeout_sec": timeout, "cmd": args}
        log_warning("run_cmd_timeout", "Subprocess timed out", result=result)
        return result
    except Exception as e:
        result = {"ok": False, "rc": -1, "error": str(e), "cmd": args}
        log_error("run_cmd_exception", "Subprocess failed with exception", result=result, traceback=traceback.format_exc())
        return result


def parse_body(handler: BaseHTTPRequestHandler) -> Dict[str, Any]:
    """Parst JSON oder form-urlencoded aus dem Request Body."""
    length = int(handler.headers.get("Content-Length", "0") or "0")
    raw = handler.rfile.read(length) if length > 0 else b""
    ctype = (handler.headers.get("Content-Type") or "").lower()

    if "application/json" in ctype and raw:
        try:
            return json.loads(raw.decode("utf-8", errors="replace"))
        except Exception as e:
            log_warning("request_json_parse_failed", "Invalid JSON request body", error=str(e), **_handler_log_context(handler))
            return {}

    try:
        return {k: v[0] for k, v in parse_qs(raw.decode("utf-8", errors="replace")).items()}
    except Exception:
        return {}



def _get_api_key_from_request(handler: BaseHTTPRequestHandler, qs: Dict[str, Any], body: Dict[str, Any]) -> str:
    hk = handler.headers.get("X-Api-Key") or handler.headers.get("x-api-key")
    if hk:
        return str(hk).strip()

    if qs and "api_key" in qs:
        try:
            return str(qs.get("api_key", [""])[0]).strip()
        except Exception:
            pass

    if body and "api_key" in body:
        return str(body.get("api_key") or "").strip()

    return ""


def _auth_or_403(handler: BaseHTTPRequestHandler, qs: Dict[str, Any], body: Dict[str, Any]) -> Dict[str, Any]:
    """Gibt {"ok":True} wenn api_key passt, sonst {"ok":False, ...}."""
    if _SERVER_CFG is None:
        return {"ok": False, "error": "server_config_missing", "detail": _SERVER_CFG_ERR}

    if validate_api_key is None:
        return {"ok": False, "error": "service_core_import_failed", "detail": _SERVICE_IMPORT_ERROR}

    provided = _get_api_key_from_request(handler, qs, body)
    return validate_api_key(provided, _SERVER_CFG)


def _pb_load_booth_config(booth_root: Path) -> Dict[str, Any]:
    p = booth_root / "config" / "config" / "config.json"
    return _pb_load_json(str(p)) or {}


def _pb_return_image_enabled_from_session(sess: Dict[str, Any]) -> Any:
    v = _pb_deep_get(sess, "render.return_image", None)
    if v is not None:
        return v

    v = _pb_deep_get(sess, "render.returnImage", None)
    if v is not None:
        return v

    v = _pb_deep_get(sess, "preview.return_image", None)
    if v is not None:
        return v

    return None



def _pb_to_positive_float(value: Any, default: float) -> float:
    try:
        num = float(value)
        if num > 0:
            return num
    except Exception:
        pass
    return float(default)


def _pb_get_booth_root_safe() -> Optional[Path]:
    try:
        if get_booth_root is None:
            return None
        root = get_booth_root()
        if root is None:
            return None
        return Path(root).resolve()
    except Exception:
        return None


def _json_file_check(path: Path, required: bool = True) -> Dict[str, Any]:
    result: Dict[str, Any] = {
        "path": str(path),
        "required": bool(required),
        "exists": False,
        "is_file": False,
        "json_ok": False,
        "error": "",
    }

    try:
        result["exists"] = path.exists()
        result["is_file"] = path.is_file()
        if not result["exists"]:
            result["error"] = "missing"
            return result
        if not result["is_file"]:
            result["error"] = "not_a_file"
            return result
        with path.open("r", encoding="utf-8-sig") as fh:
            data = json.load(fh)
        result["json_ok"] = isinstance(data, (dict, list))
        if not result["json_ok"]:
            result["error"] = "invalid_json_root"
        return result
    except Exception as e:
        result["error"] = str(e)
        return result


def _collect_startup_json_checks() -> Dict[str, Any]:
    booth_root = _pb_get_booth_root_safe()
    checks: Dict[str, Any] = {
        "server_config": _json_file_check(Path(SERVER_CFG_PATH), required=True),
    }

    if booth_root is not None:
        checks["booth_config"] = _json_file_check(booth_root / "config" / "config" / "config.json", required=False)
        checks["render_config"] = _json_file_check(booth_root / "config" / "config" / "render_config.json", required=False)
    else:
        checks["booth_config"] = {
            "path": "",
            "required": False,
            "exists": False,
            "is_file": False,
            "json_ok": False,
            "error": "booth_root_unavailable",
        }
        checks["render_config"] = {
            "path": "",
            "required": False,
            "exists": False,
            "is_file": False,
            "json_ok": False,
            "error": "booth_root_unavailable",
        }

    all_required_ok = all(
        bool(v.get("json_ok")) or not bool(v.get("required"))
        for v in checks.values()
        if isinstance(v, dict)
    )

    return {
        "ok": all_required_ok,
        "checks": checks,
    }


_STARTUP_JSON_CHECKS = _collect_startup_json_checks()


def _dnp_min_interval_sec() -> float:
    booth_root = _pb_get_booth_root_safe()
    if booth_root is None:
        return float(_DNP_DEFAULT_MIN_INTERVAL_SEC)

    cfg = _pb_load_booth_config(booth_root)
    candidates = (
        _pb_deep_get(cfg, "general.printer.dnpMinIntervalSec", None),
        _pb_deep_get(cfg, "general.printer.dnp_min_interval_sec", None),
        _pb_deep_get(cfg, "general.printer.dnp.minIntervalSec", None),
        _pb_deep_get(cfg, "general.printer.dnp.min_interval_sec", None),
        _pb_deep_get(cfg, "printer.dnpMinIntervalSec", None),
        _pb_deep_get(cfg, "printer.dnp_min_interval_sec", None),
        _pb_deep_get(cfg, "printer.dnp.minIntervalSec", None),
        _pb_deep_get(cfg, "printer.dnp.min_interval_sec", None),
        _pb_deep_get(cfg, "dnp.minIntervalSec", None),
        _pb_deep_get(cfg, "dnp.min_interval_sec", None),
    )
    for value in candidates:
        if value is not None:
            return _pb_to_positive_float(value, _DNP_DEFAULT_MIN_INTERVAL_SEC)

    return float(_DNP_DEFAULT_MIN_INTERVAL_SEC)


def _resolve_under_booth_root(p: str) -> str:
    """Wenn render_core.get_booth_root() verfügbar ist: relative Pfade darunter auflösen."""
    s = (p or "").strip()
    if not s:
        return s
    try:
        pp = Path(s).expanduser()
        if pp.is_absolute():
            return str(pp.resolve())
        if get_booth_root is None:
            return s
        booth_root = get_booth_root()
        return str((booth_root / pp).resolve())
    except Exception:
        return s


# -----------------------------
# Photo-Explorer Helpers
# -----------------------------
_PHOTO_EXTENSIONS = {".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp"}


def _resolve_photos_base(base_path_raw: str) -> Tuple[Optional[Path], Optional[Dict[str, Any]]]:
    """
    Löst den Basis-Pfad für den Photo-Explorer auf.

    Priorität:
      1. base_path Query-Parameter (absoluter Pfad vom JS übergeben, z.B. Event-Ordner)
      2. Fallback: booth/photos/

    Gibt (Path, None) bei Erfolg zurück, oder (None, Fehler-Dict) bei Fehler.
    """
    if base_path_raw:
        p = Path(base_path_raw).expanduser()
        if not p.is_absolute():
            return None, {"ok": False, "error": "base_path_not_absolute", "base_path": base_path_raw}
        resolved = p.resolve()
        return resolved, None

    # Fallback: booth/photos/
    root = _pb_get_booth_root_safe()
    if root is None:
        return None, {"ok": False, "error": "booth_root_unavailable"}
    return root / "photos", None


def _list_photos_in_dir(photos_root: Path) -> list:
    """
    Liefert alle Bilddateien unterhalb von photos_root rekursiv.
    Gibt eine sortierte Liste von Dicts zurück:
      { "name": str, "rel": str, "folder": str, "url": str, "size": int, "modified": str }
    """
    result = []
    try:
        for p in sorted(photos_root.rglob("*")):
            if not p.is_file():
                continue
            if p.suffix.lower() not in _PHOTO_EXTENSIONS:
                continue
            try:
                rel = p.relative_to(photos_root).as_posix()
                folder = rel.rsplit("/", 1)[0] if "/" in rel else ""
                stat = p.stat()
                result.append({
                    "name": p.name,
                    "rel": rel,
                    "folder": folder,
                    "url": "/photos/file?rel=" + rel,
                    "size": stat.st_size,
                    "modified": datetime.fromtimestamp(stat.st_mtime).isoformat(timespec="seconds"),
                })
            except Exception:
                continue
    except Exception as e:
        log_warning("list_photos_error", "Error while listing photos", error=str(e))
    return result


def _debug_skip_result(action: str, **extra: Any) -> Dict[str, Any]:
    result: Dict[str, Any] = {
        "ok": True,
        "debug": True,
        "skipped": True,
        "action": action,
        "message": f"{action} skipped by debug flag",
    }
    result.update(extra)
    return result


def _print_debug_skip_effective() -> bool:
    """DEBUG_SKIP_PRINT plus der per UI umschaltbare printer.debugSkipPrint aus config.json."""
    if DEBUG_SKIP_PRINT:
        return True
    booth_root = _pb_get_booth_root_safe()
    if booth_root is None:
        return False
    cfg = _pb_load_booth_config(booth_root)
    return bool(_pb_deep_get(cfg, "printer.debugSkipPrint", False))


def _normalize_endpoint_action(path: str) -> str:
    """Extrahiert enable/disable/status aus Endpunkten wie /autostart/enable."""
    try:
        return str(path).strip("/").split("/")[-1].strip().lower()
    except Exception:
        return ""


def _autostart_dispatch(action: str) -> Dict[str, Any]:
    """Delegiert reine Autostart-Aktionen abhängig vom Betriebssystem."""
    action = (action or "").strip().lower()
    if action not in ("enable", "disable", "status"):
        return {
            "ok": False,
            "error": "invalid_action",
            "allowed": ["enable", "disable", "status"],
            "action": action,
        }

    base_dir = Path(HERE).resolve()
    config = _SERVER_CFG if isinstance(_SERVER_CFG, dict) else {}
    os_name = platform.system().lower()

    if os_name == "windows":
        if _autostart_win is None:
            return {"ok": False, "error": "autostart_windows_import_failed", "detail": _AUTOSTART_WIN_IMPORT_ERROR}
        return _autostart_win.handle_action(action, base_dir=base_dir, config=config)

    if os_name == "linux":
        if _autostart_linux is None:
            return {"ok": False, "error": "autostart_linux_import_failed", "detail": _AUTOSTART_LINUX_IMPORT_ERROR}
        return _autostart_linux.handle_action(action, base_dir=base_dir, config=config)

    return {"ok": False, "error": "unsupported_os", "os": os_name, "allowed_os": ["windows", "linux"]}


def _pi_pico_print_cost_cent(pico_cfg: Dict[str, Any]) -> int:
    """
    Rundet external_pc.print_cost_euro (Dezimalzahl, z.B. 1.5) auf ganze
    Cent — Guthaben wird intern konsequent in Cent geführt (credit_core.py),
    das WebUI-Feld erlaubt aber Dezimalstellen (10/20/50-Cent-Münzen).
    """
    try:
        euro = float((pico_cfg or {}).get("print_cost_euro") or 0)
    except (TypeError, ValueError):
        euro = 0.0
    return max(0, round(euro * 100))


def _pi_pico_toggle_atomic_write(patch_key: str, value: bool) -> Dict[str, Any]:
    """
    Schreibt external_pc.<patch_key> = value atomar in server_config.json
    (tempfile + os.replace, gleiches Muster wie printer_core._atomic_write_json
    / credit_core._atomic_write_json) und hält _SERVER_CFG synchron.
    """
    global _SERVER_CFG
    try:
        current: Dict[str, Any] = {}
        if os.path.isfile(SERVER_CFG_PATH):
            with open(SERVER_CFG_PATH, "r", encoding="utf-8-sig") as f:
                current = json.load(f)
        if not isinstance(current, dict):
            current = {}
        current.setdefault("external_pc", {})
        if not isinstance(current["external_pc"], dict):
            current["external_pc"] = {}
        current["external_pc"][patch_key] = value

        directory = os.path.dirname(os.path.abspath(SERVER_CFG_PATH)) or "."
        fd, tmp = tempfile.mkstemp(prefix="._tmp_", dir=directory, text=True)
        try:
            with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
                json.dump(current, f, ensure_ascii=False, indent=2)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, SERVER_CFG_PATH)
        finally:
            if os.path.exists(tmp):
                try:
                    os.remove(tmp)
                except Exception:
                    pass

        if isinstance(_SERVER_CFG, dict):
            _SERVER_CFG.setdefault("external_pc", {})
            if not isinstance(_SERVER_CFG["external_pc"], dict):
                _SERVER_CFG["external_pc"] = {}
            _SERVER_CFG["external_pc"][patch_key] = value

        return {"ok": True}
    except Exception as e:
        return {"ok": False, "error": "server_config_write_failed", "detail": str(e)}


def _pi_pico_toggle_dispatch(kind: str, action: str) -> Dict[str, Any]:
    """
    Delegiert enable/disable/status für 'tof' bzw. 'coin' — anders als
    autostart/task_planer_service gibt es kein OS-Äquivalent, die Wahrheit
    liegt direkt in server_config.json (external_pc.tof_enabled /
    external_pc.coin_enabled). enable/disable wirken sofort auf den
    laufenden pi_pico_core-Listener (falls schon gestartet) UND werden
    persistiert, damit der nächste Server-Start denselben Zustand wieder
    einliest.
    """
    action = (action or "").strip().lower()
    if kind not in ("tof", "coin"):
        return {"ok": False, "error": "invalid_kind", "kind": kind}
    if action not in ("enable", "disable", "status"):
        return {"ok": False, "error": "invalid_action", "allowed": ["enable", "disable", "status"], "action": action}

    patch_key = "tof_enabled" if kind == "tof" else "coin_enabled"
    setter = _pi_pico_set_tof_enabled if kind == "tof" else _pi_pico_set_coin_enabled

    if action == "status":
        cfg = (_SERVER_CFG or {}).get("external_pc") if isinstance(_SERVER_CFG, dict) else {}
        enabled = bool((cfg or {}).get(patch_key))
        return {"ok": True, "enabled": enabled}

    enabled = action == "enable"

    if _pi_pico_get_status is None or setter is None:
        return {"ok": False, "error": "pi_pico_import_failed", "detail": _PI_PICO_IMPORT_ERROR}

    write_result = _pi_pico_toggle_atomic_write(patch_key, enabled)
    if not write_result.get("ok"):
        return write_result

    try:
        setter(enabled)
    except Exception as e:
        return {"ok": False, "error": "runtime_flag_update_failed", "detail": str(e)}

    # Falls der Listener noch nicht läuft (z.B. beides war vorher deaktiviert),
    # jetzt starten — start_pico_listener() ist idempotent (already_running).
    if enabled and _pi_pico_start_listener is not None and isinstance(_SERVER_CFG, dict):
        try:
            _pi_pico_start_listener(_SERVER_CFG, log_warning=log_warning, log_event=log_event)
        except Exception as e:
            log_warning("pi_pico_listener_restart_exception", "Pi Pico listener failed to (re)start after toggle", kind=kind, error=str(e))

    return {"ok": True, "enabled": enabled}


def _task_planer_service_dispatch(action: str) -> Dict[str, Any]:
    """Delegiert Task-Planer/systemd-Aktionen abhängig vom Betriebssystem."""
    action = (action or "").strip().lower()
    if action not in ("enable", "disable", "status"):
        return {
            "ok": False,
            "error": "invalid_action",
            "allowed": ["enable", "disable", "status"],
            "action": action,
        }

    base_dir = Path(HERE).resolve()
    config = _SERVER_CFG if isinstance(_SERVER_CFG, dict) else {}
    os_name = platform.system().lower()

    if os_name == "windows":
        if _task_planer_service_win is None:
            return {"ok": False, "error": "task_planer_service_windows_import_failed", "detail": _TASK_PLANER_SERVICE_WIN_IMPORT_ERROR}
        return _task_planer_service_win.handle_action(action, base_dir=base_dir, config=config)

    if os_name == "linux":
        if _systemmd_linux is None:
            return {"ok": False, "error": "systemmd_linux_import_failed", "detail": _SYSTEMMD_LINUX_IMPORT_ERROR}
        return _systemmd_linux.handle_action(action, base_dir=base_dir, config=config)

    return {"ok": False, "error": "unsupported_os", "os": os_name, "allowed_os": ["windows", "linux"]}


def _dnp_build_options(command: str, printer: Optional[str] = None, model: Optional[str] = None, device: Optional[str] = None):
    if CliOptions is None:
        return None
    return CliOptions(
        command=command,
        model=model,
        json_output=True,
        simulate=False,
        show_help=False,
        transport="auto",
        printer=printer,
        device=device,
        port=None,
        dll_path=None,
        start_port=0,
        end_port=7,
        read_timeout_ms=5000,
        post_write_delay_ms=75,
    )


def _dnp_close_transport_safely(transport: Any) -> None:
    try:
        close_fn = getattr(transport, "close", None)
        if callable(close_fn):
            close_fn()
    except Exception:
        pass


def _dnp_resolve_detected_model(detection: Any) -> Optional[str]:
    if detection is None:
        return None
    return getattr(detection, "model", None) or WindowsUsbVidPidCatalog.try_get_model(
        getattr(detection, "vendor_id", None),
        getattr(detection, "product_id", None),
    )


def _dnp_detect_and_info(printer: Optional[str] = None, model: Optional[str] = None, force: bool = False) -> Tuple[int, Dict[str, Any]]:
    global _DNP_LAST_INFO_TS

    if detect_printer is None or create_transport is None or DnpProtocolClient is None or format_status is None:
        return 500, {
            "ok": False,
            "error": "dnp_import_failed",
            "detail": _DNP_IMPORT_ERROR,
        }

    detect_options = _dnp_build_options(command="detect", printer=printer, model=model)
    if detect_options is None:
        return 500, {"ok": False, "error": "dnp_options_unavailable"}

    with _DNP_LOCK:
        min_interval_sec = _dnp_min_interval_sec()
        now = time.time()
        elapsed = now - float(_DNP_LAST_INFO_TS or 0.0)

        if (not force) and _DNP_LAST_INFO_TS and elapsed < min_interval_sec:
            retry_after = max(0.0, min_interval_sec - elapsed)
            log_warning("dnp_info_rate_limited", "DNP status request blocked by min interval", min_interval_sec=min_interval_sec, elapsed_sec=elapsed, retry_after_sec=retry_after)
            return 429, {
                "ok": False,
                "error": "timer_too_short",
                "message": "DNP-Statusabfrage zu früh",
                "min_interval_sec": round(min_interval_sec, 3),
                "elapsed_sec": round(max(0.0, elapsed), 3),
                "retry_after_sec": round(retry_after, 3),
            }

        _DNP_LAST_INFO_TS = now
        detection = detect_printer(detect_options)

        if not getattr(detection, "success", False) or not getattr(detection, "query_value", None) or not str(detection.query_value).strip():
            log_warning("dnp_printer_not_found", "DNP detection did not find a printer", printer=printer, model=model, detection={"success": getattr(detection, "success", None), "query_value": getattr(detection, "query_value", None)})
            return 200, {
                "ok": True,
                "found": False,
                "message": "kein drucker gefunden",
                "printerModel": "",
                "Printermodel": "",
                "status": "",
                "remainingPrints": None,
                "Remaining prints": None,
                "media": "",
                "Media": "",
                "freeBuffer": None,
                "Free buffer": None,
            }

        info_options = _dnp_build_options(
            command="info",
            printer=printer,
            model=model or getattr(detection, "model", None),
            device=str(detection.query_value).strip(),
        )
        if info_options is None:
            return 500, {"ok": False, "error": "dnp_options_unavailable"}

        transport = create_transport(info_options)
        try:
            client = DnpProtocolClient(transport)
            probe = client.probe()
        finally:
            _dnp_close_transport_safely(transport)

        detected_model = _dnp_resolve_detected_model(detection)

        resolved_model = None
        try:
            if resolve_printer_model is not None:
                resolved_model = resolve_printer_model(info_options)
        except Exception:
            resolved_model = None

        printer_model = resolved_model or detected_model or "unknown"

        remaining_value = probe.remaining_prints.count if probe.remaining_prints.count is not None else probe.remaining_prints.raw_value
        free_buffer_value = probe.free_buffer.count if probe.free_buffer.count is not None else probe.free_buffer.raw_value
        media_text = probe.media_type.name if str(probe.media_type.name).strip() else probe.media_type.raw_value
        status_text = format_status(probe.status)

        return 200, {
        "ok": True,
        "message": "succes",
        "detected": {
            "transport": getattr(detection, "transport", None),
            "VID": getattr(detection, "vendor_id", None),
            "PID": getattr(detection, "product_id", None),
            "Printermodel": detected_model,
            "Printermodel_raw": detected_model,
            "device_id": getattr(detection, "query_value", None),
            "printer_name": getattr(detection, "printer_name", None),
            "serial_number": getattr(detection, "serial_number", None),
        },
        "info": {
            "Printermodel": printer_model,
            "Printermodel_raw": detected_model,
            "status": status_text,
            "status_raw": probe.status.raw_code,
            "Remaining prints": remaining_value,
            "Remaining prints_raw": probe.remaining_prints.raw_value,
            "Media": media_text,
            "Media_raw": probe.media_type.raw_value,
            "Free buffer": free_buffer_value,
            "Free buffer_raw": probe.free_buffer.raw_value,
        },
        "polling": {
            "min_interval_sec": round(min_interval_sec, 3),
            "next_allowed_in_sec": round(min_interval_sec, 3),
        },
    }


# -----------------------------
# HTTP Handler
# -----------------------------
class Handler(BaseHTTPRequestHandler):
    def handle_one_request(self):
        try:
            return super().handle_one_request()
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError, OSError):
            log_warning("client_connection_aborted", "Client connection was closed while handling request", **_handler_log_context(self))
            return
        except Exception as e:
            log_error(
                "unhandled_request_exception",
                "Unhandled exception while handling HTTP request",
                error=str(e),
                traceback=traceback.format_exc(),
                **_handler_log_context(self),
            )
            try:
                return self._send_json(500, {"ok": False, "error": "unhandled_request_exception", "message": str(e)})
            except Exception:
                return

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-Api-Key")
        self.send_header("Access-Control-Max-Age", "600")

    def _send_text(self, code: int, text: str):
        try:
            if code >= 400:
                log_warning("http_text_response_error", "HTTP text response has error status", code=code, text=text, **_handler_log_context(self))
            body = (text or "").encode("utf-8")
            self.send_response(code)
            self._cors()
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError, OSError):
            return

    def _send_json(self, code: int, obj: Dict[str, Any]):
        try:
            should_log = code >= 400 or (isinstance(obj, dict) and obj.get("ok") is False)
            if should_log:
                level = logging.ERROR if code >= 500 else logging.WARNING
                log_event(
                    level,
                    "http_json_problem_response",
                    "HTTP JSON response indicates a warning/error",
                    code=code,
                    response=obj,
                    **_handler_log_context(self),
                )
            body = json_bytes(obj)
            self.send_response(code)
            self._cors()
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError, OSError):
            return

    def _send_file(self, code: int, file_path: str, mime: str, extra_headers: Optional[Dict[str, str]] = None):
        try:
            p = Path(file_path)
            if not p.exists() or not p.is_file():
                return self._send_json(404, {"ok": False, "error": "file_not_found", "file": str(p)})

            size = p.stat().st_size
            self.send_response(code)
            self._cors()
            self.send_header("Content-Type", mime or "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "no-store")
            if extra_headers:
                for k, v in extra_headers.items():
                    if v is None:
                        continue
                    self.send_header(str(k), str(v))
            self.end_headers()

            with p.open("rb") as f:
                shutil.copyfileobj(f, self.wfile, length=64 * 1024)
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError, OSError):
            log_warning("send_file_client_aborted", "Client aborted while sending file", file_path=file_path, **_handler_log_context(self))
            return
        except Exception as e:
            log_error("send_file_failed", "Could not send file", file_path=file_path, error=str(e), traceback=traceback.format_exc(), **_handler_log_context(self))
            return self._send_json(500, {"ok": False, "error": "send_file_failed", "message": str(e)})

    def _send_bytes(self, code: int, data: bytes, mime: str, extra_headers: Optional[Dict[str, str]] = None):
        """Wie _send_file, aber fuer in-memory Bytes (z.B. ZIP-Export ohne Zwischendatei)."""
        try:
            self.send_response(code)
            self._cors()
            self.send_header("Content-Type", mime or "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            if extra_headers:
                for k, v in extra_headers.items():
                    if v is None:
                        continue
                    self.send_header(str(k), str(v))
            self.end_headers()
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError, OSError):
            return

    def do_OPTIONS(self):
        self.send_response(200)
        self._cors()
        self.end_headers()

    def do_GET(self):
        u = urlparse(self.path)
        path = u.path
        qs = parse_qs(u.query)

        if path == "/":
            return self._send_text(200, "OK")

        # ------------------------------------------------------------------
        # Webapi (ehemals booth/api/*.php) — GET-Endpunkte
        # ------------------------------------------------------------------
        if path in (
            "/api/config", "/api/list_folders", "/api/list_active_templates",
            "/api/read_count_of_photos", "/api/template_info",
            "/api/template_editor_lade_config", "/api/template_editor_list_projects",
            "/api/settings_export", "/api/decimen/image",
        ):
            if webapi_routes is None:
                return self._send_json(500, {"ok": False, "error": "webapi_import_failed", "detail": _WEBAPI_IMPORT_ERROR})

            if path == "/api/config":
                return webapi_routes.rw_config_get(self, qs, {})
            if path == "/api/list_folders":
                return webapi_routes.list_folders(self, qs, {})
            if path == "/api/list_active_templates":
                return webapi_routes.list_active_templates(self, qs, {})
            if path == "/api/read_count_of_photos":
                return webapi_routes.read_count_of_photos(self, qs, {})
            if path == "/api/template_info":
                return webapi_routes.template_info(self, qs, {})
            if path == "/api/template_editor_lade_config":
                return webapi_routes.template_editor_lade_config(self, qs, {})
            if path == "/api/template_editor_list_projects":
                return webapi_routes.template_editor_list_projects(self, qs, {})
            if path == "/api/settings_export":
                return webapi_routes.settings_export(self, qs, {})
            if path == "/api/decimen/image":
                return webapi_routes.decimen_image_get(self, qs, {})

        if path == "/ping":
            return self._send_json(200, {"ok": True})

        if path == "/pico/status":
            if _pi_pico_get_status is None:
                return self._send_json(500, {"ok": False, "error": "pi_pico_import_failed", "detail": _PI_PICO_IMPORT_ERROR})
            return self._send_json(200, {"ok": True, "status": _pi_pico_get_status()})

        if path == "/credit/status":
            if _credit_get_cent is None:
                return self._send_json(500, {"ok": False, "error": "credit_core_import_failed", "detail": _CREDIT_IMPORT_ERROR})
            pico_cfg = (_SERVER_CFG or {}).get("external_pc") if isinstance(_SERVER_CFG, dict) else {}
            coin_enabled = bool((pico_cfg or {}).get("coin_enabled"))
            print_cost_cent = _pi_pico_print_cost_cent(pico_cfg)
            return self._send_json(200, {
                "ok": True,
                "credit_cent": _credit_get_cent(),
                "coin_enabled": coin_enabled,
                "print_cost_cent": print_cost_cent,
            })

        if path == "/pi_pico/list_identify":
            if _external_pc_list_identify is None:
                return self._send_json(500, {"ok": False, "error": "identify_external_pc_import_failed", "detail": _EXTERNAL_PC_IMPORT_ERROR})
            pico_cfg = (_SERVER_CFG or {}).get("external_pc") if isinstance(_SERVER_CFG, dict) else {}
            if bool((pico_cfg or {}).get("coin_enabled")):
                # Identify pausiert den Presence-/Coin-Reader-Thread für die
                # gesamte Scan-Dauer (mehrere Ports x bis zu 0.5s Timeout) --
                # ein Münzeinwurf in diesem Fenster ginge unwiderruflich
                # verloren (der Pico wiederholt COIN-Events nicht). Deshalb
                # bewusst gesperrt, solange der Münzzähler aktiv ist.
                return self._send_json(409, {"ok": False, "error": "coin_enabled_identify_blocked"})
            baudrate = int((pico_cfg or {}).get("baudrate") or 115200)
            result = _external_pc_list_identify(baudrate=baudrate)
            return self._send_json(200 if result.get("ok") else 500, result)

        if path == "/pi_pico/check_identify":
            if _external_pc_check_identify is None:
                return self._send_json(500, {"ok": False, "error": "identify_external_pc_import_failed", "detail": _EXTERNAL_PC_IMPORT_ERROR})
            pico_cfg = (_SERVER_CFG or {}).get("external_pc") if isinstance(_SERVER_CFG, dict) else {}
            if bool((pico_cfg or {}).get("coin_enabled")):
                # Gleiche Begründung wie bei list_identify oben.
                return self._send_json(409, {"ok": False, "error": "coin_enabled_identify_blocked"})
            port = (qs.get("port") or [""])[0]
            baudrate = int((pico_cfg or {}).get("baudrate") or 115200)
            result = _external_pc_check_identify(port, baudrate=baudrate)
            return self._send_json(200 if result.get("ok") else 500, result)

        if path == "/pi_pico/tof/status":
            result = _pi_pico_toggle_dispatch("tof", "status")
            return self._send_json(200 if result.get("ok") else 500, result)

        if path == "/pi_pico/coin/status":
            result = _pi_pico_toggle_dispatch("coin", "status")
            return self._send_json(200 if result.get("ok") else 500, result)

        if path == "/runtime":
            user = os.environ.get("USERNAME") or ""
            session_name = os.environ.get("SESSIONNAME") or ""
            return self._send_json(200, {
                "ok": True,
                "pid": os.getpid(),
                "host": HOST,
                "port": PORT,
                "python": sys.executable,
                "cwd": os.getcwd(),
                "here": HERE,
                "platform": platform.platform(),
                "desktop": {
                    "user": user,
                    "userDomain": os.environ.get("USERDOMAIN") or "",
                    "sessionName": session_name,
                    "isInteractive": bool(session_name) and not user.endswith("$"),
                    "isMachineAccount": user.endswith("$"),
                },
                "openfolder_import_error": _OPENFOLDER_IMPORT_ERROR,
                "closebrowser_import_error": _CLOSEBROWSER_IMPORT_ERROR,
                "autostart_win_import_error": _AUTOSTART_WIN_IMPORT_ERROR,
                "autostart_linux_import_error": _AUTOSTART_LINUX_IMPORT_ERROR,
                "task_planer_service_win_import_error": _TASK_PLANER_SERVICE_WIN_IMPORT_ERROR,
                "systemmd_linux_import_error": _SYSTEMMD_LINUX_IMPORT_ERROR,
                "printer_import_error": _PRINTER_IMPORT_ERROR,
                "render_import_error": _RENDER_IMPORT_ERROR,
                "greenwall_profile_import_error": _GREENWALL_PROFILE_IMPORT_ERROR,
                "service_import_error": _SERVICE_IMPORT_ERROR,
                "dnp_import_error": _DNP_IMPORT_ERROR,
                "pi_pico_import_error": _PI_PICO_IMPORT_ERROR,
                "external_pc_import_error": _EXTERNAL_PC_IMPORT_ERROR,
                "credit_import_error": _CREDIT_IMPORT_ERROR,
                "log_path": LOG_PATH,
                "debug_flags": {
                    "skip_render": DEBUG_SKIP_RENDER,
                    "skip_print": _print_debug_skip_effective(),
                    "skip_print_counter": DEBUG_SKIP_PRINT_COUNTER,
                    "skip_service_actions": DEBUG_SKIP_SERVICE_ACTIONS,
                    "skip_close_browser": DEBUG_SKIP_CLOSE_BROWSER,
                    "skip_openfolder": DEBUG_SKIP_OPENFOLDER,
                    "skip_filepicker": DEBUG_SKIP_FILEPICKER,
                    "skip_dnp_info": DEBUG_SKIP_DNP_INFO,
                },
                "json_checks": _STARTUP_JSON_CHECKS,
                "watchdog_port": int((_SERVER_CFG or {}).get("WatchdogPort") or 8054) if isinstance(_SERVER_CFG, dict) else 8054,
                "booth_root": str(_pb_get_booth_root_safe() or ""),
            })

        if path == "/preview/session":
            body = {}
            auth = _auth_or_403(self, qs, body)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            if get_booth_root is None:
                return self._send_json(500, {"ok": False, "error": "render_core_import_failed", "detail": _RENDER_IMPORT_ERROR})

            booth_root = get_booth_root()
            session_folder = (qs.get("session_folder", [""])[0] or "").strip()
            if not session_folder:
                return self._send_json(400, {"ok": False, "error": "missing_session_folder"})

            folder = Path(session_folder).expanduser()
            if not folder.is_absolute():
                folder = booth_root / folder
            folder = folder.resolve()

            sess_path = folder / "session.json"
            sess = _pb_load_json(str(sess_path))
            if not sess:
                return self._send_json(404, {"ok": False, "error": "session_not_found", "session_json": str(sess_path)})

            flag_val = _pb_return_image_enabled_from_session(sess)

            if flag_val is not True:
                return self._send_json(412, {
                    "ok": False,
                    "error": "missing_setting",
                    "need": "session.render.return_image",
                    "where_session": str(sess_path),
                    "found": flag_val,
                    "hint": {"render": {"return_image": True}},
                })

            rr = sess.get("renderResult") if isinstance(sess.get("renderResult"), dict) else {}
            out_path = (rr.get("output_path") or "").strip()
            if not out_path:
                return self._send_json(404, {"ok": False, "error": "no_render_result", "session_json": str(sess_path)})

            imgp = Path(out_path).expanduser()
            if not imgp.is_absolute():
                imgp = booth_root / imgp
            imgp = imgp.resolve()

            if not imgp.exists() or not imgp.is_file():
                return self._send_json(404, {"ok": False, "error": "output_missing", "output_path": str(imgp)})

            ext = imgp.suffix.lower()
            if ext not in (".jpg", ".jpeg", ".png"):
                return self._send_json(415, {"ok": False, "error": "unsupported_image_type", "ext": ext, "file": str(imgp)})

            mime = mimetypes.guess_type(str(imgp))[0] or ("image/jpeg" if ext in (".jpg", ".jpeg") else "image/png")
            return self._send_file(200, str(imgp), mime, extra_headers={
                "X-Render-Output-Name": str(rr.get("output_name", "")),
                "X-Render-Index": str(rr.get("index", "")),
            })

        if path == "/openfolder":
            if DEBUG_SKIP_OPENFOLDER:
                raw = qs.get("path", [""])[0] or ""
                return self._send_json(200, _debug_skip_result("openfolder", path=raw))

            if _openfolder_endpoint is None:
                return self._send_json(500, {"ok": False, "error": "open_folder_import_failed", "detail": _OPENFOLDER_IMPORT_ERROR})

            raw = qs.get("path", [""])[0] or ""
            create = (qs.get("create", ["1"])[0] or "1").strip().lower() in ("1", "true", "yes", "y", "on")
            cooldown = qs.get("cooldown", [str(_OPEN_DEFAULT_COOLDOWN)])[0]
            try:
                cooldown_sec = float(cooldown)
            except Exception:
                cooldown_sec = float(_OPEN_DEFAULT_COOLDOWN)

            result = _openfolder_endpoint(
                raw,
                create=create,
                cooldown_sec=cooldown_sec,
                base_dir=Path(HERE).resolve(),
            )

            if result.get("ok"):
                return self._send_json(200, result)
            if result.get("error") == "folder_not_found":
                return self._send_json(404, result)
            if result.get("error") in ("mkdir_failed",):
                return self._send_json(500, result)
            return self._send_json(400, result)

        # ------------------------------------------------------------------
        # GET /photos/list?base_path=...  — Alle Bilder im Event-Ordner als JSON
        #   base_path: absoluter Pfad zum Event-Ordner (z.B. C:\Fotos\EVENTS\Kerstin28)
        #              fehlt er, wird booth/photos/ als Fallback verwendet
        # ------------------------------------------------------------------
        if path == "/photos/list":
            base_path_raw = (qs.get("base_path", [""])[0] or "").strip()
            photos_root, err = _resolve_photos_base(base_path_raw)
            if err:
                return self._send_json(500, err)
            if not photos_root.exists():
                return self._send_json(200, {
                    "ok": True, "photos": [], "count": 0,
                    "photos_dir": str(photos_root),
                })

            items = _list_photos_in_dir(photos_root)
            return self._send_json(200, {
                "ok": True,
                "photos": items,
                "count": len(items),
                "photos_dir": str(photos_root),
            })

        # ------------------------------------------------------------------
        # GET /photos/file?rel=...&base_path=...  — Einzelnes Bild binär
        #   base_path muss mit dem bei /photos/list verwendeten übereinstimmen
        # ------------------------------------------------------------------
        if path == "/photos/file":
            rel = (qs.get("rel", [""])[0] or "").strip().lstrip("/")
            if not rel:
                return self._send_json(400, {"ok": False, "error": "missing_rel"})

            base_path_raw = (qs.get("base_path", [""])[0] or "").strip()
            photos_root, err = _resolve_photos_base(base_path_raw)
            if err:
                return self._send_json(500, err)

            target = (photos_root / rel).resolve()
            # Path-Traversal-Schutz
            try:
                target.relative_to(photos_root.resolve())
            except ValueError:
                return self._send_json(403, {"ok": False, "error": "path_traversal"})

            if target.suffix.lower() not in _PHOTO_EXTENSIONS:
                return self._send_json(415, {"ok": False, "error": "unsupported_extension", "ext": target.suffix})

            mime = mimetypes.guess_type(str(target))[0] or "image/jpeg"
            return self._send_file(200, str(target), mime)

        if path == "/service/status":
            body = {}
            auth = _auth_or_403(self, qs, body)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            if get_service_status is None:
                return self._send_json(500, {"ok": False, "error": "service_core_import_failed", "detail": _SERVICE_IMPORT_ERROR})

            exe = (qs.get("exe", [""])[0] or "").strip()
            if not exe:
                return self._send_json(400, {"ok": False, "error": "missing_exe"})

            return self._send_json(200, get_service_status(exe))

        if path == "/dnp/info":
            printer = (qs.get("printer", [""])[0] or "").strip() or None
            model = (qs.get("model", [""])[0] or "").strip() or None
            force = str(qs.get("force", [""])[0] or "").strip().lower() in ("1", "true", "yes", "y", "on")
            if DEBUG_SKIP_DNP_INFO:
                return self._send_json(200, _debug_skip_result("dnp_info", printer=printer, model=model, force=force))
            code, result = _dnp_detect_and_info(printer=printer, model=model, force=force)
            return self._send_json(code, result)

        if path == "/autostart/status":
            result = _autostart_dispatch("status")
            return self._send_json(200 if result.get("ok") else 500, result)

        if path == "/task_planer_service/status":
            result = _task_planer_service_dispatch("status")
            return self._send_json(200 if result.get("ok") else 500, result)

        if path == "/printers":
            if list_printers is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "printer_core_import_failed",
                    "message": _PRINTER_IMPORT_ERROR,
                })
            return self._send_json(200, list_printers())

        if path == "/pickUpload":
            title = qs.get("title", ["Select"])[0]
            init_path = qs.get("path", [""])[0]
            flt = qs.get("filter", ["Images|*.png;*.jpg;*.jpeg;*.webp;*.bmp;*.gif|All|*.*"])[0]
            subdir = qs.get("subdir", [""])[0]

            if DEBUG_SKIP_FILEPICKER:
                return self._send_json(200, _debug_skip_result("pick_upload", title=title, init_path=init_path, filter=flt, subdir=subdir))

            if not os.path.isfile(CORE):
                return self._send_json(500, {"ok": False, "error": "filepicker_core_not_found", "core": CORE})

            webroot = _pb_get_caddy_webroot()
            if webroot is None or not webroot.is_dir():
                return self._send_json(500, {
                    "ok": False,
                    "error": "missing_or_invalid_caddyWebroot",
                    "hint": "Setze server_config.json: { \"caddyWebroot\": \"C:/.../webroot\" }",
                    "server_config": globals().get("SERVER_CFG_PATH", ""),
                    "caddyWebroot": str(webroot) if webroot else "",
                })

            safe_subdir = _pb_sanitize_subdir(subdir)
            uploads_dir = (webroot / "uploads" / safe_subdir) if safe_subdir else (webroot / "uploads")
            try:
                uploads_dir.mkdir(parents=True, exist_ok=True)
            except Exception as e:
                return self._send_json(500, {"ok": False, "error": "uploads_dir_create_failed", "uploads_dir": str(uploads_dir), "err": str(e)})

            cmd = [
                sys.executable, CORE,
                "--mode", "file",
                "--title", title,
                "--path", init_path,
                "--filter", flt,
            ]
            r = run_cmd(cmd, timeout=180)
            picked = (r.get("out") or "").strip()
            ok = (r.get("ok") and picked != "")
            if not ok:
                return self._send_json(200, {
                    "ok": False,
                    "picked": picked,
                    "rc": r.get("rc"),
                    "err": r.get("err", ""),
                })

            src = Path(picked)
            if not src.is_file():
                return self._send_json(400, {"ok": False, "error": "picked_not_a_file", "source_abs": str(src)})

            dest_name = _pb_make_dest_name(src)
            dest = uploads_dir / dest_name
            try:
                shutil.copy2(str(src), str(dest))
            except Exception as e:
                return self._send_json(500, {"ok": False, "error": "copy_failed", "source_abs": str(src), "dest_abs": str(dest), "err": str(e)})

            try:
                rel = os.path.relpath(str(dest), str(webroot))
            except Exception:
                rel = str(Path("uploads") / (safe_subdir or "") / dest_name)
            rel_posix = rel.replace("\\", "/")
            if not rel_posix.startswith("uploads/") and rel_posix != "uploads":
                rel_posix = ("uploads/" + (safe_subdir + "/" if safe_subdir else "") + dest_name).replace("//", "/")

            mime = mimetypes.guess_type(str(dest))[0] or "application/octet-stream"
            size_bytes = int(dest.stat().st_size) if dest.exists() else None
            dates = _pb_file_dates(dest)

            return self._send_json(200, {
                "ok": True,
                "webroot": str(webroot),
                "uploads_dir": str(uploads_dir),
                "subdir": safe_subdir,
                "source_abs": str(src),
                "saved_abs": str(dest),
                "saved_rel": rel_posix,
                "saved_url": "/" + rel_posix.lstrip("/"),
                "size_bytes": size_bytes,
                "mime": mime,
                **dates,
            })

        if path == "/pick":
            mode = (qs.get("mode", ["file"])[0] or "file").lower()
            title = qs.get("title", ["Select"])[0]
            init_path = qs.get("path", [""])[0]
            flt = qs.get("filter", ["All|*.*"])[0]

            if DEBUG_SKIP_FILEPICKER:
                return self._send_json(200, _debug_skip_result("pick", mode=mode, title=title, init_path=init_path, filter=flt))

            if not os.path.isfile(CORE):
                return self._send_json(500, {"ok": False, "error": "filepicker_core_not_found", "core": CORE})

            cmd = [
                sys.executable, CORE,
                "--mode", "folder" if mode.startswith("fold") else "file",
                "--title", title,
                "--path", init_path,
                "--filter", flt,
            ]

            r = run_cmd(cmd, timeout=180)
            picked = (r.get("out") or "").strip()
            ok = (r.get("ok") and picked != "")

            return self._send_json(200, {
                "ok": ok,
                "path": picked,
                "rc": r.get("rc"),
                "err": r.get("err", ""),
            })

        return self._send_json(404, {"ok": False, "error": "not_found", "path": path})

    def do_POST(self):
        u = urlparse(self.path)
        path = u.path
        qs = parse_qs(u.query)

        # ------------------------------------------------------------------
        # Webapi multipart/form-data Endpunkte — MUESSEN vor parse_body()
        # abgefangen werden, sonst ist der Request-Body-Stream schon vom
        # generischen JSON/urlencoded-Parser konsumiert.
        # ------------------------------------------------------------------
        if path in (
            "/api/set_active_template", "/api/template_editor_import",
            "/api/template_editor_upload_asset", "/api/settings_import",
        ):
            if webapi_routes is None or webapi_parse_multipart is None:
                return self._send_json(500, {"ok": False, "error": "webapi_import_failed", "detail": _WEBAPI_IMPORT_ERROR})

            fields, files = webapi_parse_multipart(self)

            if path == "/api/set_active_template":
                uploads = files.get("zip") or files.get("zip[]") or []
                return webapi_routes.set_active_template(self, qs, uploads)

            if path == "/api/template_editor_import":
                zip_files = files.get("zip") or []
                upload = zip_files[0] if zip_files else None
                return webapi_routes.template_editor_import(self, qs, upload)

            if path == "/api/template_editor_upload_asset":
                file_files = files.get("file") or []
                upload = file_files[0] if file_files else None
                return webapi_routes.template_editor_upload_asset(self, qs, fields, upload)

            if path == "/api/settings_import":
                zip_files = files.get("zip") or []
                upload = zip_files[0] if zip_files else None
                return webapi_routes.settings_import(self, qs, upload)

        data = parse_body(self)

        # ------------------------------------------------------------------
        # Webapi JSON-Endpunkte (ehemals booth/api/*.php)
        # ------------------------------------------------------------------
        if path in (
            "/api/config", "/api/session_snapshot", "/api/template_set_active",
            "/api/template_editor_save_config", "/api/template_editor_save",
            "/api/template_editor_export", "/api/decimen/prepare",
        ):
            if webapi_routes is None:
                return self._send_json(500, {"ok": False, "error": "webapi_import_failed", "detail": _WEBAPI_IMPORT_ERROR})

            if path == "/api/config":
                return webapi_routes.rw_config_post(self, qs, data)
            if path == "/api/session_snapshot":
                return webapi_routes.session_snapshot(self, qs, data)
            if path == "/api/template_set_active":
                return webapi_routes.template_set_active(self, qs, data)
            if path == "/api/template_editor_save_config":
                return webapi_routes.template_editor_save_config(self, qs, data)
            if path == "/api/template_editor_save":
                return webapi_routes.template_editor_save(self, qs, data)
            if path == "/api/template_editor_export":
                return webapi_routes.template_editor_export(self, qs, data)
            if path == "/api/decimen/prepare":
                return webapi_routes.decimen_prepare_image(self, qs, data)

        if path == "/closebrowser":
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            if DEBUG_SKIP_CLOSE_BROWSER:
                return self._send_json(200, _debug_skip_result("closebrowser"))

            if _close_browser_from_request is None:
                return self._send_json(500, {"ok": False, "error": "close_browser_import_failed", "detail": _CLOSEBROWSER_IMPORT_ERROR})

            force = str(data.get("force") or "").strip().lower() in ("1", "true", "yes", "y", "on")
            client_ip, client_port = self.client_address[0], int(self.client_address[1])
            ua = self.headers.get("User-Agent") or ""

            result = _close_browser_from_request(
                client_ip=client_ip,
                client_port=client_port,
                server_ip=HOST,
                server_port=PORT,
                user_agent=ua,
                force=force,
            )

            code = 200 if result.get("ok") else (400 if result.get("error") else 500)
            return self._send_json(code, result)

        if path == "/shutdown":
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            self._send_json(200, {"ok": True, "shuttingDown": True, "pid": os.getpid()})
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return

        if path == "/greenwall/profile":
            if create_greenwall_profile_from_path is None or get_default_profile_dir is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "greenwall_profile_import_failed",
                    "detail": _GREENWALL_PROFILE_IMPORT_ERROR,
                })

            reference_image_path = str(
                data.get("reference_image_path")
                or data.get("image_path")
                or data.get("path")
                or ""
            ).strip()
            if not reference_image_path:
                return self._send_json(400, {
                    "ok": False,
                    "error": "missing_reference_image_path",
                    "message": "Provide an absolute source image path in 'reference_image_path'.",
                    "need": ["reference_image_path"],
                })

            src = Path(reference_image_path).expanduser()
            if not src.is_absolute():
                return self._send_json(400, {
                    "ok": False,
                    "error": "path_not_absolute",
                    "message": "reference_image_path must be an absolute path.",
                    "reference_image_path": reference_image_path,
                })

            base_dir = Path(HERE).resolve()
            requested_output_dir = str(data.get("output_dir") or "").strip()
            profile_name = str(data.get("profile_name") or "").strip() or None

            if requested_output_dir:
                output_dir = Path(_resolve_under_booth_root(requested_output_dir)).expanduser().resolve()
            else:
                output_dir = get_default_profile_dir(base_dir=base_dir)

            try:
                result = create_greenwall_profile_from_path(
                    image_path=str(src.resolve()),
                    output_dir=output_dir,
                    profile_name=profile_name,
                )
            except FileNotFoundError as e:
                return self._send_json(404, {"ok": False, "error": "reference_image_not_found", "message": str(e)})
            except Exception as e:
                return self._send_json(500, {"ok": False, "error": "greenwall_profile_create_failed", "message": str(e)})

            code = 200 if result.get("ok") else 400
            return self._send_json(code, result)

        if path == "/render/collage":
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            if DEBUG_SKIP_RENDER:
                return self._send_json(200, _debug_skip_result("render_collage"))

            if render_collage_api is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "render_core_import_failed",
                    "detail": _RENDER_IMPORT_ERROR,
                })

            base_dir = Path(HERE).resolve()
            with _RENDER_LOCK:
                result = render_collage_api(data, base_dir=base_dir)

            code = 200 if result.get("ok") else 400
            return self._send_json(code, result)

        if path in ("/render_from_session", "/render/fromSession"):
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            session_folder = str(data.get("session_folder") or "").strip()

            if DEBUG_SKIP_RENDER:
                debug_result = _debug_skip_result(
                    "render_from_session",
                    session_folder=session_folder,
                )

                try:
                    api_key = str((_SERVER_CFG or {}).get("AuthKey") or "").strip()
                except Exception:
                    api_key = ""

                if session_folder and api_key:
                    from urllib.parse import quote

                    debug_result["preview_url"] = (
                        f"http://{HOST}:{PORT}/preview/session"
                        f"?api_key={quote(api_key)}&session_folder={quote(session_folder)}"
                    )

                return self._send_json(200, debug_result)

            if render_from_session is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "render_core_import_failed",
                    "detail": _RENDER_IMPORT_ERROR,
                })

            if not session_folder:
                return self._send_json(400, {
                    "ok": False,
                    "error": "missing_session_folder",
                })

            base_dir = Path(HERE).resolve()
            with _RENDER_LOCK:
                result = render_from_session(session_folder, base_dir=base_dir)

            if result.get("ok"):
                try:
                    api_key = str((_SERVER_CFG or {}).get("AuthKey") or "").strip()
                except Exception:
                    api_key = ""

                if api_key:
                    from urllib.parse import quote

                    result["preview_url"] = (
                        f"http://{HOST}:{PORT}/preview/session"
                        f"?api_key={quote(api_key)}&session_folder={quote(session_folder)}"
                    )

            code = 200 if result.get("ok") else 400
            return self._send_json(code, result)

        if path == "/print/default":
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            if print_image is None or bump_print_counter is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "printer_core_import_failed",
                    "message": _PRINTER_IMPORT_ERROR,
                })

            image_path = str(data.get("image_path") or "").strip()
            event_file = str(data.get("event_file") or "").strip()

            try:
                copies = int(data.get("copies") or 1)
            except Exception:
                copies = 1
            if copies < 1:
                copies = 1
            if copies > 20:
                copies = 20

            printer_name = str(data.get("printerName") or data.get("printer_name") or "").strip() or None

            if not image_path:
                return self._send_json(400, {"ok": False, "error": "missing_image_path"})
            if not event_file:
                return self._send_json(400, {"ok": False, "error": "missing_event_file"})

            image_path_res = _resolve_under_booth_root(image_path)
            event_file_res = _resolve_under_booth_root(event_file)

            log_event(
                logging.INFO,
                "print_default_requested",
                "Print request received",
                image_path=image_path_res,
                event_file=event_file_res,
                copies=copies,
                printer=printer_name,
            )

            with _PRINT_LOCK:
                if _print_debug_skip_effective():
                    log_event(
                        logging.WARNING,
                        "print_default_skipped_debug",
                        "Print skipped by debug flag",
                        image_path=image_path_res,
                        event_file=event_file_res,
                        copies=copies,
                        printer=printer_name,
                    )
                    return self._send_json(200, {
                        **_debug_skip_result("print_default", image_path=image_path_res, event_file=event_file_res, copies=copies, printer=printer_name),
                        "printed": False,
                        "counter_updated": False,
                    })

                pr = print_image(image_path_res, copies=copies, printer_name=printer_name)
                if not pr.get("ok"):
                    log_event(
                        logging.ERROR,
                        "print_default_failed",
                        "Print failed",
                        image_path=image_path_res,
                        event_file=event_file_res,
                        copies=copies,
                        printer=printer_name,
                        result=pr,
                    )
                    return self._send_json(400, {"ok": False, "printed": False, **pr})
                log_event(
                    logging.INFO,
                    "print_default_printed",
                    "Print command completed",
                    image_path=image_path_res,
                    event_file=event_file_res,
                    copies=copies,
                    printer=printer_name,
                    result=pr,
                )

                if DEBUG_SKIP_PRINT_COUNTER:
                    return self._send_json(200, {
                        "ok": True,
                        "printed": True,
                        "copies": copies,
                        "image_path": image_path_res,
                        "event_file": event_file_res,
                        "printer": printer_name,
                        "print_method": pr.get("method"),
                        "counter_updated": False,
                        "debug": True,
                        "message": "print counter skipped by debug flag",
                    })

                cr = bump_print_counter(event_file_res, inc=copies)
                if not cr.get("ok"):
                    log_event(
                        logging.ERROR,
                        "print_default_counter_failed",
                        "Print counter update failed after print",
                        image_path=image_path_res,
                        event_file=event_file_res,
                        copies=copies,
                        printer=printer_name,
                        print=pr,
                        counter=cr,
                    )
                    return self._send_json(500, {
                        "ok": False,
                        "printed": True,
                        "copies": copies,
                        "image_path": image_path_res,
                        "event_file": event_file_res,
                        "printer": printer_name,
                        "print": pr,
                        "counter": cr,
                    })
                log_event(
                    logging.INFO,
                    "print_default_completed",
                    "Print request completed",
                    image_path=image_path_res,
                    event_file=event_file_res,
                    copies=copies,
                    printer=printer_name,
                    print=pr,
                    counter=cr,
                )

                return self._send_json(200, {
                    "ok": True,
                    "printed": True,
                    "copies": copies,
                    "image_path": image_path_res,
                    "event_file": event_file_res,
                    "printer": printer_name,
                    "print_method": pr.get("method"),
                    "counter_before": cr.get("counter_before"),
                    "counter_after": cr.get("counter_after"),
                    "max_prints": cr.get("max_prints"),
                    "counter_updated": True,
                })

        if path == "/print/test":
            # Test-Druck: rendert das aktive Template mit farbigen Placeholder-Bildern
            # und schickt das Ergebnis an den Drucker. Kein Counter-Increment.
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            if print_image is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "printer_core_import_failed",
                    "message": _PRINTER_IMPORT_ERROR,
                })
            if render_collage_api is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "render_core_import_failed",
                    "detail": _RENDER_IMPORT_ERROR,
                })

            printer_name = str(data.get("printerName") or data.get("printer_name") or "").strip() or None

            try:
                import tempfile, shutil, xml.etree.ElementTree as _ET
                from PIL import Image as _Image, ImageDraw as _ImageDraw, ImageFont as _ImageFont

                booth_root = get_booth_root()

                # template_dir: vom Editor mitgeschickt (für Test-Druck aus Editor)
                # templateName: Alternative dazu -- Name statt Pfad (ehemals von
                # booth/api/test_print.php vor dem Proxy-Call aufgelöst, jetzt
                # direkt hier, da Browser den booth_root nicht kennt).
                # Fallback: activeTemplate (für zukünftige andere Aufrufer)
                template_dir_raw = str(data.get("template_dir") or "").strip()
                template_name_raw = str(data.get("templateName") or "").strip()

                if template_dir_raw:
                    active_template_dir = Path(template_dir_raw).resolve()
                elif template_name_raw and webapi_routes is not None:
                    active_template_dir = webapi_routes.resolve_template_dir_for_name(template_name_raw)
                else:
                    active_template_dir = booth_root / "activeTemplate"

                template_xml = active_template_dir / "template.xml"
                if not template_xml.exists():
                    return self._send_json(400, {"ok": False, "error": "template_not_found", "path": str(template_xml)})

                # Bunte Placeholder-Farben passend zum Editor
                _PLACEHOLDER_COLORS = [
                    (255,  99, 132),
                    ( 54, 162, 235),
                    (255, 206,  86),
                    ( 75, 192, 192),
                    (153, 102, 255),
                    (255, 159,  64),
                ]

                # Foto-Layer aus Template lesen um Anzahl + Größen zu kennen
                _tree = _ET.parse(template_xml)
                _root = _tree.getroot()
                _photo_layers = [
                    n for n in _root.findall("layer")
                    if (n.attrib.get("type") or "").strip().lower() == "photo"
                ]
                if not _photo_layers:
                    return self._send_json(400, {"ok": False, "error": "no_photo_layers_in_template"})

                # Placeholder-Fotos direkt in den Template-Ordner schreiben —
                # nur so findet der Renderer Assets (assets/bg.png) relativ zum input_dir.
                # finally-Block löscht die temporären Foto-Dateien zuverlässig wieder.
                written_placeholders: list = []
                try:
                    for node in _photo_layers:
                        idx = int(node.attrib.get("index") or 1)
                        w = max(int(node.attrib.get("w") or 800), 1)
                        h = max(int(node.attrib.get("h") or 600), 1)
                        color = _PLACEHOLDER_COLORS[(idx - 1) % len(_PLACEHOLDER_COLORS)]
                        img = _Image.new("RGB", (w, h), color)
                        draw = _ImageDraw.Draw(img)
                        label = f"FOTO {idx}"
                        try:
                            font = _ImageFont.truetype("arial.ttf", size=max(32, h // 8))
                        except Exception:
                            font = _ImageFont.load_default()
                        try:
                            bbox = draw.textbbox((0, 0), label, font=font)
                            tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
                        except AttributeError:
                            tw, th = draw.textsize(label, font=font)
                        draw.text(((w - tw) // 2, (h - th) // 2), label, fill=(255, 255, 255), font=font)
                        dest = active_template_dir / f"Photo_{idx}.jpg"
                        img.save(dest, "JPEG", quality=90)
                        written_placeholders.append(dest)

                    tmp_out = Path(tempfile.mkdtemp(prefix="pb_testprint_out_"))
                    try:
                        out_dir = tmp_out / "out"
                        orig_dir = tmp_out / "orig"
                        out_dir.mkdir()
                        orig_dir.mkdir()

                        render_cfg_path = booth_root / "config" / "config" / "render_config.json"
                        render_payload = {
                            "template": str(template_xml),
                            "input_dir": str(active_template_dir),
                            "output_collage": str(out_dir),
                            "output_originals": str(orig_dir),
                            "prefix": "testprint_",
                            "ext": ".jpg",
                        }
                        if render_cfg_path.exists():
                            render_payload["render_config"] = str(render_cfg_path)

                        base_dir = Path(HERE).resolve()
                        with _RENDER_LOCK:
                            render_result = render_collage_api(render_payload, base_dir=base_dir)

                        if not render_result.get("ok"):
                            return self._send_json(400, {"ok": False, "error": "render_failed", "detail": render_result})

                        collage_path = render_result.get("output_path") or ""
                        if not collage_path or not Path(collage_path).exists():
                            return self._send_json(500, {"ok": False, "error": "render_output_missing"})

                        with _PRINT_LOCK:
                            if _print_debug_skip_effective():
                                return self._send_json(200, {
                                    **_debug_skip_result("print_test", collage_path=collage_path, printer=printer_name),
                                    "printed": False,
                                    "test_print": True,
                                })
                            pr = print_image(collage_path, copies=1, printer_name=printer_name)

                        if not pr.get("ok"):
                            return self._send_json(400, {"ok": False, "printed": False, "test_print": True, **pr})

                        return self._send_json(200, {
                            "ok": True,
                            "printed": True,
                            "test_print": True,
                            "collage_path": collage_path,
                            "printer": printer_name,
                            "print_method": pr.get("method"),
                            "photo_count": len(_photo_layers),
                        })
                    finally:
                        shutil.rmtree(tmp_out, ignore_errors=True)
                finally:
                    for p in written_placeholders:
                        try:
                            p.unlink()
                        except Exception:
                            pass

            except Exception as exc:
                log_event(logging.ERROR, "print_test_error", "Test-print failed", error=str(exc))
                return self._send_json(500, {"ok": False, "error": "test_print_exception", "message": str(exc)})

        if path == "/dnp/info":
            printer = str(data.get("printer") or "").strip() or None
            model = str(data.get("model") or "").strip() or None
            force = bool(data.get("force"))
            if DEBUG_SKIP_DNP_INFO:
                return self._send_json(200, _debug_skip_result("dnp_info", printer=printer, model=model, force=force))
            code, result = _dnp_detect_and_info(printer=printer, model=model, force=force)
            return self._send_json(code, result)

        if path in ("/autostart/enable", "/autostart/disable", "/autostart/status"):
            action = _normalize_endpoint_action(path)
            log_event(logging.INFO, "autostart_action_requested", "Autostart action requested", action=action, os=platform.system(), **_handler_log_context(self))
            result = _autostart_dispatch(action)
            code = 200 if result.get("ok") else (400 if result.get("error") in ("invalid_action", "unsupported_os") else 500)
            return self._send_json(code, result)

        if path in ("/task_planer_service/enable", "/task_planer_service/disable", "/task_planer_service/status"):
            action = _normalize_endpoint_action(path)
            log_event(logging.INFO, "task_planer_service_action_requested", "Task planer/systemd action requested", action=action, os=platform.system(), **_handler_log_context(self))
            result = _task_planer_service_dispatch(action)
            code = 200 if result.get("ok") else (400 if result.get("error") in ("invalid_action", "unsupported_os") else 500)
            return self._send_json(code, result)

        if path in ("/pi_pico/tof/enable", "/pi_pico/tof/disable"):
            action = _normalize_endpoint_action(path)
            log_event(logging.INFO, "pi_pico_tof_toggle_requested", "ToF toggle requested", action=action, **_handler_log_context(self))
            result = _pi_pico_toggle_dispatch("tof", action)
            code = 200 if result.get("ok") else (400 if result.get("error") in ("invalid_action", "invalid_kind") else 500)
            return self._send_json(code, result)

        if path in ("/pi_pico/coin/enable", "/pi_pico/coin/disable"):
            action = _normalize_endpoint_action(path)
            log_event(logging.INFO, "pi_pico_coin_toggle_requested", "Coin toggle requested", action=action, **_handler_log_context(self))
            result = _pi_pico_toggle_dispatch("coin", action)
            code = 200 if result.get("ok") else (400 if result.get("error") in ("invalid_action", "invalid_kind") else 500)
            return self._send_json(code, result)

        if path == "/pico/capture_state":
            # capture_flow.js meldet Start/Ende eines Capture-Vorgangs, damit
            # pi_pico_core.py währenddessen keine ToF-ausgelösten StartLiveView-
            # IPC-Calls an die CameraBridge schickt (konkurriert sonst mit dem
            # laufenden CapturePhoto()-Zyklus um dieselbe Kamera-Hardware,
            # sichtbar als "MTP device busy" im Worker-Log).
            if _pi_pico_set_capture_active is None:
                return self._send_json(500, {"ok": False, "error": "pi_pico_import_failed", "detail": _PI_PICO_IMPORT_ERROR})
            active = bool(data.get("active"))
            try:
                _pi_pico_set_capture_active(active)
            except Exception as e:
                return self._send_json(500, {"ok": False, "error": "set_capture_active_failed", "detail": str(e)})
            return self._send_json(200, {"ok": True, "active": active})

        if path == "/credit/spend":
            if _credit_spend is None:
                return self._send_json(500, {"ok": False, "error": "credit_core_import_failed", "detail": _CREDIT_IMPORT_ERROR})

            pico_cfg = (_SERVER_CFG or {}).get("external_pc") if isinstance(_SERVER_CFG, dict) else {}
            coin_enabled = bool((pico_cfg or {}).get("coin_enabled"))
            if not coin_enabled:
                return self._send_json(403, {"ok": False, "error": "coin_disabled"})

            # Preis kommt bewusst serverseitig aus server_config.json, nicht
            # aus dem Request-Body — das Frontend kann den Preis nicht manipulieren.
            print_cost_cent = _pi_pico_print_cost_cent(pico_cfg)
            if print_cost_cent <= 0:
                return self._send_json(400, {"ok": False, "error": "no_print_cost_configured"})

            result = _credit_spend(print_cost_cent, log_warning=log_warning, log_event=log_event)
            code = 200 if result.get("ok") else (402 if result.get("error") == "insufficient_credit" else 400)
            return self._send_json(code, result)

        if path in ("/service/start", "/service/stop", "/service/restart"):
            auth = _auth_or_403(self, qs, data)
            if not auth.get("ok"):
                return self._send_json(403, {"ok": False, **auth})

            exe = str(data.get("exe") or "").strip()

            if DEBUG_SKIP_SERVICE_ACTIONS:
                result = _debug_skip_result("service_action", endpoint=path, exe=exe)
                log_warning("service_action_skipped", "Service action skipped by debug flag", endpoint=path, exe=exe, result=result, **_handler_log_context(self))
                return self._send_json(200, result)

            if _SERVER_CFG is None:
                return self._send_json(500, {"ok": False, "error": "server_config_missing", "detail": _SERVER_CFG_ERR})

            if not exe:
                return self._send_json(400, {"ok": False, "error": "missing_exe"})

            log_event(logging.INFO, "service_action_requested", "Service action requested", endpoint=path, exe=exe, **_handler_log_context(self))

            try:
                if path == "/service/start":
                    if start_service is None:
                        return self._send_json(500, {"ok": False, "error": "service_core_import_failed", "detail": _SERVICE_IMPORT_ERROR})
                    result = start_service(exe, _SERVER_CFG)

                elif path == "/service/stop":
                    if stop_service is None:
                        return self._send_json(500, {"ok": False, "error": "service_core_import_failed", "detail": _SERVICE_IMPORT_ERROR})
                    result = stop_service(exe)

                else:
                    if restart_service is None:
                        return self._send_json(500, {"ok": False, "error": "service_core_import_failed", "detail": _SERVICE_IMPORT_ERROR})
                    result = restart_service(exe, _SERVER_CFG)

                if isinstance(result, dict) and result.get("ok") is False:
                    log_warning("service_action_failed", "Service action returned ok=false", endpoint=path, exe=exe, result=result, **_handler_log_context(self))
                else:
                    log_event(logging.INFO, "service_action_result", "Service action completed", endpoint=path, exe=exe, result=result, **_handler_log_context(self))
                return self._send_json(200, result)

            except Exception as e:
                result = {
                    "ok": False,
                    "error": "service_action_exception",
                    "message": str(e),
                }
                log_error("service_action_exception", "Service action raised an exception", endpoint=path, exe=exe, error=str(e), traceback=traceback.format_exc(), **_handler_log_context(self))
                return self._send_json(500, result)

        if path == "/printers/default":
            if set_default_printer is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "printer_core_import_failed",
                    "message": _PRINTER_IMPORT_ERROR,
                })
            name = str(data.get("printer") or "").strip()
            return self._send_json(200, set_default_printer(name))

        if path == "/printers/dialog":
            if open_printer_gui is None:
                return self._send_json(500, {
                    "ok": False,
                    "error": "printer_core_import_failed",
                    "message": _PRINTER_IMPORT_ERROR,
                })
            name = str(data.get("printer") or "").strip()
            kind = str(data.get("kind") or "overview").strip()
            return self._send_json(200, open_printer_gui(name if name else None, kind))

        return self._send_json(404, {"ok": False, "error": "not_found", "path": path})

    def log_message(self, format, *args):
        # Normale Access-Logs bleiben aus. Warnings/Errors werden zentral über _send_json/Exceptions geloggt.
        return


# -----------------------------
# Server Start
# -----------------------------
def main():
    log_event(logging.INFO, "python_server_starting", "Python tool server starting", host=HOST, port=PORT, here=HERE, python=sys.executable, log_path=LOG_PATH)
    print(
        f"Tool server: http://{HOST}:{PORT}\n"
        f"  GET  /ping\n"
        f"  GET  /runtime\n"
        f"  GET  /pick?mode=file|folder&title=...&path=...&filter=...\n"
        f"  GET  /openfolder?path=...&create=1&cooldown=2\n"
        f"  GET  /dnp/info?printer=...&model=...  (min interval from config/config.json, default 60s)\n"
        f"  POST /dnp/info              {{\"printer\":\"...\",\"model\":\"...\"}}  (min interval from config/config.json, default 60s)\n"
        f"  POST /closebrowser         {{\"api_key\":\"...\",\"force\":false}}\n"
        f"  GET  /printers\n"
        f"  POST /printers/default     {{\"printer\":\"...\"}}\n"
        f"  POST /printers/dialog      {{\"printer\":\"...\",\"kind\":\"overview|properties|preferences\"}}\n"
        f"  POST /print/default        {{\"image_path\":\"...\",\"event_file\":\"...\",\"copies\":1}}\n"
        f"  POST /print/test           {{\"printerName\":\"...\"}}  (Test-Druck: aktives Template mit Placeholdern, kein Counter)\n"
        f"  GET  /service/status?exe=...&api_key=...\n"
        f"  POST /service/start        {{\"exe\":\"...\",\"api_key\":\"...\"}}\n"
        f"  POST /service/stop         {{\"exe\":\"...\",\"api_key\":\"...\"}}\n"
        f"  POST /service/restart      {{\"exe\":\"...\",\"api_key\":\"...\"}}\n"
        f"  POST /greenwall/profile    {{\"reference_image_path\":\"C:/.../ref.jpg\"}}\n"
        f"  POST /render/collage       {{...}}\n"
        f"  POST /render_from_session  {{\"session_folder\":\"...\"}}\n"
        f"  GET  /preview/session?api_key=...&session_folder=...\n"
        f"  GET  /photos/list          (kein Auth) listet alle Bilder in booth/photos/\n"
        f"  GET  /photos/file?rel=...  (kein Auth) liefert einzelnes Bild binär\n"
        f"  POST /shutdown             {{\"api_key\":\"...\"}}\n"
        f"Debug flags:\n"
        f"  render={DEBUG_SKIP_RENDER} print={DEBUG_SKIP_PRINT} print_counter={DEBUG_SKIP_PRINT_COUNTER}\n"
        f"  service_actions={DEBUG_SKIP_SERVICE_ACTIONS} close_browser={DEBUG_SKIP_CLOSE_BROWSER}\n"
        f"  openfolder={DEBUG_SKIP_OPENFOLDER} filepicker={DEBUG_SKIP_FILEPICKER} dnp_info={DEBUG_SKIP_DNP_INFO}\n"
        f"Config:\n"
        f"  server_config.json = {SERVER_CFG_PATH}\n"
        f"Core:\n"
        f"  filepicker_core.py = {CORE}\n"
        f"  printer_core.py    = {os.path.join(HERE, 'printer_core.py')}\n"
        f"  service_core.py    = {os.path.join(HERE, 'service_core.py')}\n"
        f"  render_core.py     = {os.path.join(HERE, 'render_core.py')}\n"
        f"  open_folder.py     = {os.path.join(HERE, 'open_folder.py')}\n"
        f"  close_browser.py   = {os.path.join(HERE, 'close_browser.py')}\n"
        f"  autostart_win.py   = {os.path.join(HERE, 'autostart_win.py')}\n"
        f"  autostart_linux.py = {os.path.join(HERE, 'autostart_linux.py')}\n"
        f"  task_planer_service_win.py = {os.path.join(HERE, 'task_planer_service_win.py')}\n"
        f"  systemmd_linux.py  = {os.path.join(HERE, 'systemmd_linux.py')}\n"
        f"  main_dnp.py        = {os.path.join(HERE, 'main_dnp.py')}\n"
        f"  common_dnp.py      = {os.path.join(HERE, 'common_dnp.py')}\n"
    )

    print("JSON-Checks:")
    try:
        checks = (_STARTUP_JSON_CHECKS or {}).get("checks", {})
        for name, info in checks.items():
            if not isinstance(info, dict):
                continue
            status = "OK" if info.get("json_ok") else ("OPTIONAL_MISSING" if (not info.get("required") and not info.get("exists")) else "ERROR")
            print(f"  {name}: {status} -> {info.get('path', '')}")
            if info.get("error") and status != "OK":
                print(f"    detail: {info.get('error')}")
                log_warning("startup_json_check_problem", "Startup JSON check problem", name=name, status=status, info=info)
    except Exception as e:
        print(f"  startup json check failed: {e}")
        log_error("startup_json_check_exception", "Startup JSON check raised exception", error=str(e), traceback=traceback.format_exc())

    if _credit_load is not None:
        try:
            _credit_load(log_warning=log_warning)
        except Exception as e:
            log_warning("credit_load_exception", "Credit balance failed to load at startup", error=str(e), traceback=traceback.format_exc())

    if _pi_pico_start_listener is not None:
        try:
            _pi_pico_start_listener(
                _SERVER_CFG if isinstance(_SERVER_CFG, dict) else {},
                log_warning=log_warning,
                log_event=log_event,
            )
        except Exception as e:
            log_warning("pi_pico_listener_start_exception", "Pi Pico listener failed to start", error=str(e), traceback=traceback.format_exc())

    try:
        httpd = ThreadingHTTPServer((HOST, PORT), Handler)
        log_event(logging.INFO, "python_server_listening", "Python tool server is listening", host=HOST, port=PORT)
        httpd.serve_forever()
    except OSError as e:
        msg = str(e).lower()
        if "address already in use" in msg or "10048" in msg or "eaddrinuse" in msg:
            log_warning("one_instance_port_in_use_on_bind", "Configured port is already in use while binding", host=HOST, port=PORT, error=str(e))
            print(f"[one-instance] Port {HOST}:{PORT} is already in use -> assume server is running -> exit")
            sys.exit(0)
        log_error("python_server_bind_failed", "Could not bind HTTP server", host=HOST, port=PORT, error=str(e), traceback=traceback.format_exc())
        raise
    except KeyboardInterrupt:
        log_event(logging.INFO, "python_server_shutdown_keyboard", "Python tool server stopped by KeyboardInterrupt", host=HOST, port=PORT)
        print("\nShutting down...")
        sys.exit(0)


if __name__ == "__main__":
    main()
