#!/usr/bin/env python3
# =============================================================================
# Конвертер стратегий zapret1 (.bat / nfqws) в zapret2 (.nfqws2 / nfqws2)
# =============================================================================
#
# Скрипт разбирает .bat-стратегию, извлекает профили winws/winws2 и создаёт
# shell-файл .nfqws2 с массивами ZAPRET2_TCP_PORTS, ZAPRET2_UDP_PORTS,
# ZAPRET2_BLOBS и ZAPRET2_ARGS.
#
# Поддерживаются оба поколения .bat:
#   * старые стратегии Flowseal на winws.exe (zapret1) — табличная
#     конвертация опций --dpi-desync в --lua-desync;
#   * новые стратегии Flowseal на winws2.exe (уже zapret2) — параметры
#     переносятся напрямую, санкционированные переменные Flowseal
#     раскрываются, blobs.lua заменяется на ZAPRET2_BLOBS, а --wf-tcp-out /
#     --wf-udp-out — на ZAPRET2_TCP_PORTS / ZAPRET2_UDP_PORTS.
#
# Исходные .bat-файлы никогда не изменяются. Существующий .nfqws2
# по умолчанию не перезаписывается (для этого нужен --force).
#
# Примеры:
#   ./convert_zapret1_to_zapret2.py "zapret-latest/general (FAKE_TLS_AUTO_ALT3).bat"
#   ./convert_zapret1_to_zapret2.py --all
#   ./convert_zapret1_to_zapret2.py --all --input-dir ../zapret-discord-youtube-new
#   ./convert_zapret1_to_zapret2.py -o /tmp/test.nfqws2 custom-strategies/general_SIMPLE_FAKE.bat
#
# Ограничения:
#   * GameFilter (профили только с %GameFilterTCP%/%GameFilterUDP%) не
#     поддерживается zapret2 и пропускается с предупреждением;
#   * сложные/редкие действия (fakeddisorder, udplen, ipfrag, tamper и т.п.)
#     не конвертируются, о них выводится предупреждение;
#   * в нативных стратегиях winws2 пути к Lua-файлам (%LUA%) и бинарным
#     блобам (%BIN%) должны существовать в каталоге --zapret-dir (по
#     умолчанию — рядом с .bat, если там есть bin/ и lists/);
#   * отсутствующие Lua-файлы и блобы, на которые ссылается стратегия,
#     по умолчанию копируются из --zapret-dir в --runtime-dir (zapret-latest);
#     существующие там файлы никогда не перезаписываются (--no-sync-assets
#     отключает копирование);
#   * полного 1:1 соответствия между nfqws и nfqws2 нет, поэтому результат
#     обязательно проверяется через nfqws2 --dry-run.
# =============================================================================

from __future__ import annotations

import argparse
import filecmp
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Optional


# -----------------------------------------------------------------------------
# Константы и регулярные выражения
# -----------------------------------------------------------------------------

GAME_FILTER_RE = re.compile(r"%GameFilter(?:TCP|UDP)?%", re.IGNORECASE)
WINWS_RE = re.compile(r"winws(?:2)?\.exe\"?\s*(.*)", re.IGNORECASE | re.DOTALL)

# Опции, которые не относятся к конкретному профилю и обрабатываются отдельно.
GLOBAL_PORT_KEYS = {"--wf-tcp", "--wf-udp"}
IGNORED_STARTUP_KEYS = {
    "--version",
    "--ssl-no-revoke",
    "--ssl-revoke-best-effort",
}

KNOWN_KEYS = {
    "--filter-tcp",
    "--filter-udp",
    "--filter-l3",
    "--filter-l7",
    "--hostlist",
    "--hostlist-domains",
    "--hostlist-exclude",
    "--hostlist-exclude-domains",
    "--ipset",
    "--ipset-exclude",
    "--ip-id",
    "--wssize",
    "--dpi-desync",
    "--dpi-desync-any-protocol",
    "--dpi-desync-autottl",
    "--dpi-desync-autottl6",
    "--dpi-desync-badack-increment",
    "--dpi-desync-badseq-increment",
    "--dpi-desync-cutoff",
    "--dpi-desync-fake-discord",
    "--dpi-desync-fake-http",
    "--dpi-desync-fake-quic",
    "--dpi-desync-fake-stun",
    "--dpi-desync-fake-syndata",
    "--dpi-desync-fake-tls",
    "--dpi-desync-fake-tls-mod",
    "--dpi-desync-fake-unknown",
    "--dpi-desync-fake-unknown-udp",
    "--dpi-desync-fakedsplit-mod",
    "--dpi-desync-fakedsplit-pattern",
    "--dpi-desync-fooling",
    "--dpi-desync-hostfakesplit-midhost",
    "--dpi-desync-hostfakesplit-mod",
    "--dpi-desync-repeats",
    "--dpi-desync-split-pos",
    "--dpi-desync-split-seqovl",
    "--dpi-desync-split-seqovl-pattern",
    "--dpi-desync-start",
    "--dpi-desync-ts-increment",
    "--dpi-desync-ttl",
    "--dpi-desync-ttl6",
}

SUPPORTED_ACTIONS = {
    "fake",
    "multisplit",
    "multidisorder",
    "fakedsplit",
    "hostfakesplit",
    "syndata",
}

# Действия, у которых фулинг применяется к фейковым пакетам.
FAKE_LIKE_ACTIONS = {"fake", "fakedsplit", "hostfakesplit"}

# Безопасные встроенные блобы nfqws2.
BUILTIN_BLOBS = {
    "fake_default_tls",
    "fake_default_http",
    "fake_default_quic",
}

DEFAULT_BLOB_NAMES = {
    "quic_initial_www_google_com.bin": "quic_google",
    "ACTIVE_DISCORD_UDP.bin": "discord_udp",
    "tls_clienthello_www_sferum_ru.bin": "sferum",
    "tls_clienthello_www_google_com.bin": "google_tls",
    "tls_clienthello_sochi_park.bin": "sochi_tls",
    "tls_clienthello_4pda_to.bin": "tls_4pda",
    "stun.bin": "stun",
    "stun2.bin": "stun2",
    "ACTIVE_GAME_UDP.bin": "game_udp",
    "quic_initial_4pda_to.bin": "quic_4pda",
}

# Имена блобов из lua/blobs.lua Flowseal (новые стратегии winws2/winws тоже).
NATIVE_BLOB_FILES = {
    "ACTIVE_DISCORD": "ACTIVE_DISCORD_UDP.bin",
    "ACTIVE_GAME": "ACTIVE_GAME_UDP.bin",
    "quic_4pda": "quic_initial_4pda_to.bin",
    "quic_5ka": "quic_initial_5ka_ru.bin",
    "quic_lemana": "quic_initial_lemana_pro.bin",
    "quic_rutube": "quic_initial_rutube_ru.bin",
    "quic_steam_chat": "quic_initial_steam_chat_com.bin",
    "quic_steamcomm": "quic_initial_steamcommunity_com.bin",
    "quic_steamstatic": "quic_initial_steamstatic_com.bin",
    "quic_tencent": "quic_initial_tencent_com.bin",
    "quic_google": "quic_initial_www_google_com.bin",
    "quic_google2": "quic_initial_www_google_com_2.bin",
    "quic_google3": "quic_initial_www_google_com_3.bin",
    "stun": "stun.bin",
    "stun2": "stun2.bin",
    "tls_4pda": "tls_clienthello_4pda_to.bin",
    "tls_5ka": "tls_clienthello_5ka_ru.bin",
    "tls_awswaf": "tls_clienthello_awswaf_com.bin",
    "tls_onetrust": "tls_clienthello_max_ru.bin",
    "tls_sochi_park": "tls_clienthello_sochi_park.bin",
    "tls_steam_chat": "tls_clienthello_steam_chat_com.bin",
    "tls_steamstatic": "tls_clienthello_steamstatic_com.bin",
    "tls_teamspeak": "tls_clienthello_teamspeak_com.bin",
    "tls_google": "tls_clienthello_www_google_com.bin",
    "tls_google2": "tls_clienthello_www_google_com_2.bin",
    "tls_google3": "tls_clienthello_www_google_com_3.bin",
    "tls_sferum": "tls_clienthello_www_sferum_ru.bin",
}

NATIVE_PORT_KEYS = {
    "--wf-tcp",
    "--wf-tcp-in",
    "--wf-tcp-out",
    "--wf-udp",
    "--wf-udp-in",
    "--wf-udp-out",
}

NATIVE_BLOB_ARG_KEYS = {"blob", "seqovl_pattern", "pattern", "fallback"}

# Маркер GameFilter внутри native-команды: такие порты в zapret2 не переносятся.
GAMEFILTER_MARKER = "__ZAPRET_GAMEFILTER__"
UNRESOLVED_VAR_RE = re.compile(r"%[A-Za-z_][A-Za-z0-9_]*%")

# Пользовательские списки, которые сервис создаёт автоматически при установке.
# В свежем клоне Flowseal их может не быть, поэтому для --dry-run создаём
# пустые заглушки во временном каталоге, не изменяя исходный репозиторий.
SERVICE_USER_LIST_FILES = (
    "ipset-exclude-user.txt",
    "list-general-user.txt",
    "list-exclude-user.txt",
)

# Значения по умолчанию из service.bat Flowseal, если его нет рядом с .bat.
FLOWSEAL_YOUTUBE_WS_MODES = {
    "disabled": ("", ""),
    "ws-fake": (
        "--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5 "
        "--lua-desync=multidisorder:pos=1,midsld:ip_id=zero",
        "--blob=gz:0x00000000",
    ),
    "ws-disorder": ("--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero", ""),
    "ws-disorder2": (
        "--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero",
        "",
    ),
}
FLOWSEAL_YOUTUBE_WS_OPTIONS = (
    '--wf-tcp-empty=1 --ipcache-hostname=1 --lua-init=@"..\\lua\\wssize-retry.lua"'
)
FLOWSEAL_YOUTUBE_WS_PROFILE = (
    "--name=GooglevideoWS --filter-tcp=443 --hostlist-domains=googlevideo.com "
    "--payload=all --lua-desync=wssize_first_retry "
    "--lua-desync=wssize_fixer:wsize=1:scale=1 --payload=tls_client_hello "
    "%YoutubeWSActions% --new"
)

# -----------------------------------------------------------------------------
# Модели данных
# -----------------------------------------------------------------------------

@dataclass
class RawProfile:
    index: int
    protocol: str
    ports: str
    options: list[tuple[str, Optional[str]]]
    had_game_filter: bool = False


@dataclass
class StrategyLine:
    tokens: list[str]
    comment: Optional[str] = None


@dataclass
class Strategy:
    source: Path
    tcp_ports: str = ""
    udp_ports: str = ""
    blobs: list[tuple[str, str]] = field(default_factory=list)
    lines: list[StrategyLine] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    is_native: bool = False


# -----------------------------------------------------------------------------
# Разбор .bat
# -----------------------------------------------------------------------------

def read_bat(path: Path) -> str:
    text = path.read_text(encoding="utf-8-sig", errors="replace")
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    # Перенос строки в cmd: "^" в конце строки.
    text = re.sub(r"\^\s*\n", " ", text)
    # cmd-экранирование: ^! -> !, ^& -> & и т.п.
    text = re.sub(r"\^(.)", r"\1", text, flags=re.DOTALL)
    return text


def tokenize_cmd(text: str) -> list[str]:
    """Разбивает командную строку Windows на токены, убирая кавычки."""
    tokens: list[str] = []
    current: list[str] = []
    in_quotes = False

    for ch in text:
        if ch == '"':
            in_quotes = not in_quotes
            continue
        if ch.isspace() and not in_quotes:
            if current:
                tokens.append("".join(current))
                current = []
            continue
        current.append(ch)

    if current:
        tokens.append("".join(current))
    return tokens


def parse_option(token: str) -> Optional[tuple[str, Optional[str]]]:
    if not token.startswith("--"):
        return None
    if "=" in token:
        key, value = token.split("=", 1)
        return key, value
    return token, None


def clean_ports(value: Optional[str]) -> str:
    if not value:
        return ""
    value = GAME_FILTER_RE.sub("", value)
    parts = [part.strip() for part in value.split(",")]
    return ",".join(part for part in parts if part)


def infer_protocol(options: list[tuple[str, Optional[str]]], global_tcp: str, global_udp: str) -> tuple[str, str]:
    """Определяет протокол и порты для профиля без --filter-tcp/--filter-udp."""
    l7_values = [value for key, value in options if key == "--filter-l7" and value]
    l7 = ",".join(l7_values).lower()

    udp_markers = ("quic", "discord", "stun", "wireguard", "dht")
    tcp_markers = ("http", "tls")

    if any(marker in l7 for marker in udp_markers) and not any(marker in l7 for marker in tcp_markers):
        return "udp", global_udp
    if any(marker in l7 for marker in tcp_markers):
        return "tcp", global_tcp
    return "", ""


def parse_bat(path: Path, warnings: list[str]) -> tuple[str, str, list[RawProfile]]:
    text = read_bat(path)
    match = WINWS_RE.search(text)
    if not match:
        raise ValueError("в файле не найдена команда winws.exe")

    body = match.group(1)
    tokens = tokenize_cmd(body)
    if not tokens:
        raise ValueError("после winws.exe нет аргументов")

    # Глобальные порты могут встречаться до первого --new.
    global_tcp = ""
    global_udp = ""
    raw_profiles: list[list[str]] = []
    current: list[str] = []

    for token in tokens:
        if token == "--new":
            raw_profiles.append(current)
            current = []
            continue
        current.append(token)
    raw_profiles.append(current)

    profiles: list[RawProfile] = []
    global_game_filter = False

    for raw_index, raw_tokens in enumerate(raw_profiles, start=1):
        options: list[tuple[str, Optional[str]]] = []
        had_game_filter = False

        index = 0
        while index < len(raw_tokens):
            token = raw_tokens[index]
            index += 1

            parsed = parse_option(token)
            if parsed is None:
                # Одиночные "-" и прочий мусор в .bat пропускаем.
                if token and token not in {"-", "/"}:
                    warnings.append(f"профиль {raw_index}: пропущен неизвестный токен {token!r}")
                continue

            key, value = parsed

            # nfqws1 допускает форму "--key value" наряду с "--key=value".
            if (
                value is None
                and key in KNOWN_KEYS
                and index < len(raw_tokens)
                and not raw_tokens[index].startswith("--")
            ):
                value = raw_tokens[index]
                index += 1

            if key in GLOBAL_PORT_KEYS:
                if value is None:
                    warnings.append(f"профиль {raw_index}: {key} без значения пропущен")
                    continue
                if GAME_FILTER_RE.search(value):
                    global_game_filter = True
                cleaned = clean_ports(value)
                if key == "--wf-tcp":
                    global_tcp = cleaned
                else:
                    global_udp = cleaned
                continue

            if key in IGNORED_STARTUP_KEYS:
                warnings.append(f"профиль {raw_index}: {key} не относится к nfqws2 и пропущен")
                continue

            if key in {"--filter-tcp", "--filter-udp"} and value and GAME_FILTER_RE.search(value):
                had_game_filter = True

            options.append((key, value))

        if not options:
            continue

        tcp_values = [value for key, value in options if key == "--filter-tcp" and value]
        udp_values = [value for key, value in options if key == "--filter-udp" and value]

        if tcp_values and udp_values:
            warnings.append(
                f"профиль {raw_index}: одновременно --filter-tcp и --filter-udp; "
                "будут созданы два независимых профиля"
            )
            for protocol, values in (("tcp", tcp_values), ("udp", udp_values)):
                ports = clean_ports(values[-1])
                if ports:
                    profiles.append(RawProfile(raw_index, protocol, ports, options, had_game_filter))
            continue

        if tcp_values:
            protocol, ports = "tcp", clean_ports(tcp_values[-1])
        elif udp_values:
            protocol, ports = "udp", clean_ports(udp_values[-1])
        else:
            protocol, ports = infer_protocol(options, global_tcp, global_udp)

        if not protocol or not ports:
            if had_game_filter:
                warnings.append(
                    f"профиль {raw_index}: состоит только из GameFilter-портов, "
                    "zapret2 не поддерживает GameFilter — профиль пропущен"
                )
            else:
                warnings.append(
                    f"профиль {raw_index}: не удалось определить протокол/порты "
                    "(нет filter-tcp/filter-udp и не удалось определить L7)"
                )
            continue

        profiles.append(RawProfile(raw_index, protocol, ports, options, had_game_filter))

    if global_game_filter:
        warnings.append(
            "из глобальных --wf-tcp/--wf-udp удалены порты GameFilter — "
            "zapret2 не поддерживает GameFilter"
        )

    # Если --wf-tcp/--wf-udp не заданы, собираем объединение портов профилей,
    # чтобы .nfqws2 содержал корректные порты для файрвола.
    if not global_tcp:
        global_tcp = merge_ports(profile.ports for profile in profiles if profile.protocol == "tcp")
    if not global_udp:
        global_udp = merge_ports(profile.ports for profile in profiles if profile.protocol == "udp")

    return global_tcp, global_udp, profiles


def merge_ports(port_lists: Iterable[str]) -> str:
    seen: list[str] = []
    for port_list in port_lists:
        for port in port_list.split(","):
            port = port.strip()
            if port and port not in seen:
                seen.append(port)
    return ",".join(seen)


# -----------------------------------------------------------------------------
# Опции профиля
# -----------------------------------------------------------------------------

def values(options: Iterable[tuple[str, Optional[str]]], key: str) -> list[str]:
    return [value for option_key, value in options if option_key == key and value is not None]


def last(options: Iterable[tuple[str, Optional[str]]], key: str) -> Optional[str]:
    result = values(options, key)
    return result[-1] if result else None


def flag_enabled(options: Iterable[tuple[str, Optional[str]]], key: str) -> bool:
    """Проверяет булев флаг вида --key, --key=1 или --key=0."""
    enabled = False
    for option_key, value in options:
        if option_key != key:
            continue
        if value is None:
            enabled = True
        else:
            enabled = value.strip().lower() in {"1", "yes", "true", "on"}
    return enabled


# -----------------------------------------------------------------------------
# Пути и блобы
# -----------------------------------------------------------------------------

def normalize_path(value: str, zapret_dir: Path, default_dir: Optional[str]) -> str:
    value = value.strip().strip('"')
    value = value.replace("%BIN%", "bin/").replace("%LISTS%", "lists/")
    value = value.replace("\\", "/")
    value = re.sub(r"^%~dp0", "", value)
    value = re.sub(r"^\./", "", value)
    value = re.sub(r"/{2,}", "/", value)

    # Убираем абсолютный префикс каталога zapret, чтобы файл был переносимым.
    zapret_prefix = zapret_dir.resolve().as_posix().rstrip("/") + "/"
    if value.startswith(zapret_prefix):
        value = value[len(zapret_prefix):]

    if os.path.isabs(value):
        try:
            value = Path(value).resolve().relative_to(zapret_dir.resolve()).as_posix()
        except ValueError:
            pass

    if default_dir and "/" not in value and not value.startswith("0x"):
        value = f"{default_dir}/{value}"

    return value


class BlobRegistry:
    def __init__(self, zapret_dir: Path, warnings: list[str]):
        self.zapret_dir = zapret_dir
        self.warnings = warnings
        self.entries: list[tuple[str, str]] = []
        self.by_path: dict[str, str] = {}
        self.by_name: dict[str, str] = {}

    def _unique_name(self, base: str) -> str:
        name = base
        suffix = 2
        while name in self.by_name and self.by_name[name] != base:
            name = f"{base}_{suffix}"
            suffix += 1
        return name

    def add_file(self, value: str, hint: str = "") -> str:
        path = normalize_path(value, self.zapret_dir, "bin")
        if path.startswith("0x"):
            return path
        if path in self.by_path:
            return self.by_path[path]

        base_name = Path(path).name
        base = DEFAULT_BLOB_NAMES.get(base_name)
        if not base:
            stem = re.sub(r"\.[^.]+$", "", base_name)
            base = re.sub(r"[^A-Za-z0-9_]+", "_", stem).strip("_").lower()
            if not base:
                base = "blob"
            if base[0].isdigit():
                base = "b_" + base

        name = self._unique_name(base)
        self.by_path[path] = name
        self.by_name[name] = path
        self.entries.append((name, "@" + path))
        return name

    def add_hex(self, value: str) -> str:
        return value

    def add_zeros(self, size: int) -> str:
        name = f"zeros{size}"
        if name not in self.by_name:
            self.by_name[name] = "0x" + ("00" * size)
            self.entries.append((name, "0x" + ("00" * size)))
        return name

    def blob_ref(self, value: str, kind: str = "fake") -> str:
        value = value.strip().strip('"')
        if value == "!" or value.startswith("!+"):
            if value.startswith("!+"):
                self.warnings.append(
                    f"fake-tls={value}: смещение после '!' не поддерживается, "
                    "используется встроенный fake_default_tls"
                )
            return "fake_default_tls"
        if value.startswith("0x"):
            return value
        if value in BUILTIN_BLOBS:
            return value
        if kind == "list":
            return normalize_path(value, self.zapret_dir, "lists")
        # nfqws2 принимает в pattern только 0xHEX или имя --blob.
        # Поэтому файл-паттерн регистрируется как блоб и передаётся по имени.
        return self.add_file(value, kind)


# -----------------------------------------------------------------------------
# Аргументы действий nfqws2
# -----------------------------------------------------------------------------

@dataclass
class ActionContext:
    repeats: Optional[str] = None
    fooling: list[str] = field(default_factory=list)
    badseq_increment: Optional[str] = None
    badack_increment: Optional[str] = None
    ts_increment: Optional[str] = None
    ip_id: Optional[str] = None
    ttl: Optional[str] = None
    ttl6: Optional[str] = None
    autottl: Optional[str] = None
    autottl6: Optional[str] = None
    tls_mod: Optional[str] = None
    split_pos: Optional[str] = None
    seqovl: Optional[str] = None
    seqovl_pattern: Optional[str] = None
    fsplit_pattern: Optional[str] = None
    hostfakesplit_host: Optional[str] = None
    hostfakesplit_midhost: Optional[str] = None
    fake_syndata: Optional[str] = None

    def fooling_params(self, action: str) -> list[str]:
        params: list[str] = []
        modes = {mode.strip().lower() for mode in self.fooling if mode.strip()}

        # В nfqws1 фулинг применялся только к фейковым пакетам.
        # Реальные сегменты multisplit/multidisorder и syndata шли
        # без фулинга (FOOL_NONE), поэтому не переносим его на них.
        if action not in FAKE_LIKE_ACTIONS:
            return params

        if "ts" in modes:
            params.append(f"tcp_ts={self.ts_increment or '-600000'}")

        if "badseq" in modes:
            params.append(f"tcp_seq={self.badseq_increment or '-10000'}")
            params.append(f"tcp_ack={self.badack_increment or '-66000'}")
            params.append("tcp_ts_up")
        if "md5sig" in modes:
            params.append("tcp_md5")
        if "datanoack" in modes:
            params.append("tcp_flags_unset=ack")
        if "badsum" in modes:
            params.append("badsum")
        if "hopbyhop" in modes:
            params.append("ip6_hopbyhop")
        if "hopbyhop2" in modes:
            params.append("ip6_hopbyhop2")

        return params

    def common_params(self, action: str, with_repeats: bool = False) -> list[str]:
        params = self.fooling_params(action)

        if with_repeats and self.repeats:
            params.append(f"repeats={self.repeats}")
        if self.ip_id:
            params.append(f"ip_id={self.ip_id}")

        # В nfqws1 --dpi-desync-ttl/autottl задавали TTL только фейковых
        # пакетов. В nfqws2 ip_ttl на multisplit/multidisorder изменил бы
        # TTL и настоящих сегментов, поэтому передаём их только fake-подобным
        # действиям (у fakedsplit/hostfakesplit nfqws2 применяет фулинг
        # исключительно к фейкам).
        if action in FAKE_LIKE_ACTIONS:
            if self.ttl:
                params.append(f"ip_ttl={self.ttl}")
            if self.ttl6:
                params.append(f"ip6_ttl={self.ttl6}")
            if self.autottl:
                params.append(f"ip_autottl={self.autottl}")
            if self.autottl6:
                params.append(f"ip6_autottl={self.autottl6}")

        return params


def build_actions(
    actions: list[str],
    payload_kind: str,
    fake_blobs: list[str],
    ctx: ActionContext,
    registry: BlobRegistry,
    warnings: list[str],
    profile_label: str,
) -> list[str]:
    """Создаёт список строк для --lua-desync."""
    result: list[str] = []

    for action in actions:
        if action == "fake":
            blobs = fake_blobs or [default_fake_blob(payload_kind, registry, warnings, profile_label)]
            for index, blob in enumerate(blobs):
                params = [f"blob={blob}"]
                # В nfqws1 tls_mod применяется только к последнему fake-tls блобу.
                if payload_kind == "tls" and ctx.tls_mod and ctx.tls_mod != "none" and index == len(blobs) - 1:
                    params.append(f"tls_mod={ctx.tls_mod}")
                params.extend(ctx.common_params("fake", with_repeats=True))
                result.append("fake:" + ":".join(params))

        elif action == "multisplit":
            params: list[str] = []
            if ctx.split_pos:
                params.append(f"pos={ctx.split_pos}")
            if ctx.seqovl:
                params.append(f"seqovl={ctx.seqovl}")
            if ctx.seqovl_pattern:
                params.append(f"seqovl_pattern={ctx.seqovl_pattern}")
            params.extend(ctx.common_params("multisplit"))
            result.append("multisplit" + (":" + ":".join(params) if params else ""))

        elif action == "multidisorder":
            params = []
            if ctx.split_pos:
                params.append(f"pos={ctx.split_pos}")
            if ctx.seqovl:
                params.append(f"seqovl={ctx.seqovl}")
            if ctx.seqovl_pattern:
                params.append(f"seqovl_pattern={ctx.seqovl_pattern}")
            params.extend(ctx.common_params("multidisorder"))
            result.append("multidisorder" + (":" + ":".join(params) if params else ""))

        elif action == "fakedsplit":
            params = []
            if ctx.split_pos:
                params.append(f"pos={ctx.split_pos}")
            if ctx.seqovl:
                params.append(f"seqovl={ctx.seqovl}")
            if ctx.seqovl_pattern:
                params.append(f"seqovl_pattern={ctx.seqovl_pattern}")
            if ctx.fsplit_pattern:
                params.append(f"pattern={ctx.fsplit_pattern}")
            params.extend(ctx.common_params("fakedsplit", with_repeats=True))
            result.append("fakedsplit" + (":" + ":".join(params) if params else ""))

        elif action == "hostfakesplit":
            params = []
            if ctx.hostfakesplit_host:
                params.append(f"host={ctx.hostfakesplit_host}")
            if ctx.hostfakesplit_midhost:
                params.append(f"midhost={ctx.hostfakesplit_midhost}")
            params.extend(ctx.common_params("hostfakesplit", with_repeats=True))
            result.append("hostfakesplit" + (":" + ":".join(params) if params else ""))

        elif action == "syndata":
            params = []
            if ctx.fake_syndata:
                params.append(f"blob={ctx.fake_syndata}")
            params.extend(ctx.common_params("syndata", with_repeats=True))
            result.append("syndata" + (":" + ":".join(params) if params else ""))

        else:
            warnings.append(f"{profile_label}: действие --dpi-desync={action} не поддерживается и пропущено")

    return result


def default_fake_blob(
    payload_kind: str,
    registry: BlobRegistry,
    warnings: list[str],
    profile_label: str,
) -> str:
    if payload_kind == "tls":
        return "fake_default_tls"
    if payload_kind == "http":
        return "fake_default_http"
    if payload_kind == "quic":
        return "fake_default_quic"
    if payload_kind in {"discord", "stun", "unknown_udp"}:
        return registry.add_zeros(64)
    if payload_kind == "unknown_tcp":
        return registry.add_zeros(256)
    warnings.append(f"{profile_label}: нет fake-блоба для payload={payload_kind}, используется 64 нулевых байта")
    return registry.add_zeros(64)


# -----------------------------------------------------------------------------
# Фильтры и общие параметры профиля
# -----------------------------------------------------------------------------

def normalize_filter_value(key: str, value: str, zapret_dir: Path) -> str:
    if key in {"--hostlist", "--hostlist-exclude", "--ipset", "--ipset-exclude"}:
        return normalize_path(value, zapret_dir, "lists")
    if key in {"--hostlist-domains", "--hostlist-exclude-domains"}:
        return value
    return value


def base_filter_tokens(profile: RawProfile, zapret_dir: Path) -> list[str]:
    result: list[str] = [f"--filter-{profile.protocol}={profile.ports}"]
    passthrough = [
        "--filter-l3",
        "--hostlist",
        "--hostlist-domains",
        "--hostlist-exclude",
        "--hostlist-exclude-domains",
        "--ipset",
        "--ipset-exclude",
    ]
    for key in passthrough:
        for value in values(profile.options, key):
            result.append(f"{key}={normalize_filter_value(key, value, zapret_dir)}")
    return result


def make_range(start: Optional[str], cutoff: Optional[str], warnings: list[str], profile_label: str) -> Optional[str]:
    if not start and not cutoff:
        return None

    def parse(value: str) -> Optional[tuple[str, str]]:
        match = re.fullmatch(r"([nds])(\d+)", value.strip().lower())
        if not match:
            warnings.append(f"{profile_label}: неподдерживаемый диапазон {value!r} (ожидается nN/dN/sN)")
            return None
        return match.group(1), match.group(2)

    parsed_start = parse(start) if start else None
    parsed_cutoff = parse(cutoff) if cutoff else None
    if start and not parsed_start:
        parsed_start = None
    if cutoff and not parsed_cutoff:
        parsed_cutoff = None

    if parsed_start and parsed_cutoff:
        if parsed_start[0] != parsed_cutoff[0]:
            warnings.append(
                f"{profile_label}: режимы start/cutoff не совпадают ({start}/{cutoff}), "
                "диапазон не перенесён"
            )
            return None
        return f"{parsed_start[0]}{parsed_start[1]}<{parsed_cutoff[0]}{parsed_cutoff[1]}"

    if parsed_cutoff:
        mode, number = parsed_cutoff
        return f"{mode}1<{mode}{number}"

    if parsed_start:
        mode, number = parsed_start
        return f"{mode}{number}-"

    return None


# -----------------------------------------------------------------------------
# Конвертация профиля
# -----------------------------------------------------------------------------

def parse_fooling(value: Optional[str]) -> list[str]:
    if not value:
        return []
    return [part.strip() for part in value.split(",") if part.strip()]


def parse_hostfakesplit_mod(value: Optional[str], warnings: list[str], profile_label: str) -> tuple[Optional[str], Optional[str]]:
    if not value:
        return None, None
    host = None
    midhost = None
    for part in value.split(","):
        part = part.strip()
        if part.startswith("host="):
            host = part[5:]
        elif part.startswith("midhost="):
            midhost = part[8:]
        elif part.startswith("altorder="):
            warnings.append(
                f"{profile_label}: hostfakesplit altorder={part[9:]} не поддерживается nfqws2 "
                "и отброшен (действие сохранено с остальными параметрами)"
            )
        elif part and part != "none":
            warnings.append(f"{profile_label}: неизвестный hostfakesplit-mod {part!r} пропущен")
    return host, midhost


def parse_tls_mod(value: Optional[str]) -> Optional[str]:
    if not value:
        return None
    return value


def normalize_autottl(value: Optional[str]) -> Optional[str]:
    """nfqws2 требует полный формат delta,min-max; nfqws1 допускал только delta."""
    if not value or value == "-":
        return None
    value = value.strip()
    if "," in value:
        return value
    if ":" in value:
        delta, minmax = value.split(":", 1)
        return f"{delta},{minmax}"
    return f"{value},3-20"


def parse_wssize(value: Optional[str]) -> Optional[str]:
    if not value:
        return None
    value = value.strip()
    if ":" in value:
        wsize, scale = value.split(":", 1)
        if wsize.strip() == "0":
            # В nfqws1 --wssize=0 отключает изменение окна.
            return None
        return f"wssize:wsize={wsize}:scale={scale}"
    if value == "0":
        return None
    return f"wssize:wsize={value}"


def convert_profile(
    profile: RawProfile,
    registry: BlobRegistry,
    zapret_dir: Path,
    warnings: list[str],
) -> list[StrategyLine]:
    label = f"профиль {profile.index}"

    if profile.had_game_filter:
        warnings.append(
            f"{label}: порты GameFilter удалены — zapret2 не поддерживает GameFilter"
        )

    action_value = last(profile.options, "--dpi-desync")
    if not action_value:
        warnings.append(f"{label}: нет --dpi-desync, профиль пропущен")
        return []

    actions = [part.strip() for part in action_value.split(",") if part.strip()]
    if not actions:
        warnings.append(f"{label}: пустой --dpi-desync, профиль пропущен")
        return []

    unknown_actions = [action for action in actions if action not in SUPPORTED_ACTIONS]
    if unknown_actions:
        warnings.append(
            f"{label}: действия {', '.join(unknown_actions)} не поддерживаются и будут пропущены"
        )

    ctx = ActionContext(
        repeats=last(profile.options, "--dpi-desync-repeats"),
        fooling=parse_fooling(last(profile.options, "--dpi-desync-fooling")),
        badseq_increment=last(profile.options, "--dpi-desync-badseq-increment"),
        badack_increment=last(profile.options, "--dpi-desync-badack-increment"),
        ts_increment=last(profile.options, "--dpi-desync-ts-increment"),
        ip_id=last(profile.options, "--ip-id"),
        ttl=last(profile.options, "--dpi-desync-ttl"),
        ttl6=last(profile.options, "--dpi-desync-ttl6"),
        autottl=normalize_autottl(last(profile.options, "--dpi-desync-autottl")),
        autottl6=normalize_autottl(last(profile.options, "--dpi-desync-autottl6")),
        tls_mod=parse_tls_mod(last(profile.options, "--dpi-desync-fake-tls-mod")),
        split_pos=last(profile.options, "--dpi-desync-split-pos"),
        seqovl=last(profile.options, "--dpi-desync-split-seqovl"),
        seqovl_pattern=None,
        fsplit_pattern=None,
        fake_syndata=None,
    )

    # Паттерны и фейки, требующие файлов/hex.
    seqovl_pattern_value = last(profile.options, "--dpi-desync-split-seqovl-pattern")
    if seqovl_pattern_value:
        ctx.seqovl_pattern = registry.blob_ref(seqovl_pattern_value, kind="pattern")

    fsplit_pattern_value = last(profile.options, "--dpi-desync-fakedsplit-pattern")
    if fsplit_pattern_value:
        ctx.fsplit_pattern = registry.blob_ref(fsplit_pattern_value, kind="pattern")

    fake_syndata_value = last(profile.options, "--dpi-desync-fake-syndata")
    if fake_syndata_value:
        ctx.fake_syndata = registry.blob_ref(fake_syndata_value)

    fsplit_mod_value = last(profile.options, "--dpi-desync-fakedsplit-mod")
    if fsplit_mod_value and fsplit_mod_value != "none":
        warnings.append(f"{label}: fakedsplit-mod={fsplit_mod_value} не поддерживается и пропущен")

    wssize_action = parse_wssize(last(profile.options, "--wssize"))

    hfs_mod_value = last(profile.options, "--dpi-desync-hostfakesplit-mod")
    ctx.hostfakesplit_host, ctx.hostfakesplit_midhost = parse_hostfakesplit_mod(
        hfs_mod_value, warnings, label
    )
    midhost_value = last(profile.options, "--dpi-desync-hostfakesplit-midhost")
    if midhost_value:
        ctx.hostfakesplit_midhost = midhost_value

    # Списки фейков для каждого типа payload.
    fake_tls = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-tls")]
    fake_http = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-http")]
    fake_quic = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-quic")]
    fake_discord = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-discord")]
    fake_stun = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-stun")]
    fake_unknown = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-unknown")]
    fake_unknown_udp = [registry.blob_ref(value) for value in values(profile.options, "--dpi-desync-fake-unknown-udp")]

    # Диапазон start/cutoff.
    range_value = make_range(
        last(profile.options, "--dpi-desync-start"),
        last(profile.options, "--dpi-desync-cutoff"),
        warnings,
        label,
    )

    # Фильтр l7 из исходного профиля.
    source_l7 = last(profile.options, "--filter-l7")
    source_l7_set = {part.strip().lower() for part in source_l7.split(",")} if source_l7 else set()

    base_tokens = base_filter_tokens(profile, zapret_dir)
    any_protocol = flag_enabled(profile.options, "--dpi-desync-any-protocol")

    lines: list[StrategyLine] = []

    # syndata - SYN-пакет, он обрабатывается до определения L7/hostname.
    if "syndata" in actions and source_l7_set:
        warnings.append(
            f"{label}: syndata в профиле с --filter-l7 не увидит SYN; "
            "для неё нужен отдельный профиль без filter-l7"
        )
    if "syndata" in actions and any(
        key in {"--hostlist", "--hostlist-domains"} for key, _ in profile.options
    ):
        warnings.append(
            f"{label}: syndata с хостлистами не сработает на SYN без --ipcache-hostname; "
            "рассмотрите отдельный профиль без хостлиста"
        )

    if wssize_action and any(
        key in {"--hostlist", "--hostlist-domains"} for key, _ in profile.options
    ):
        warnings.append(
            f"{label}: wssize с хостлистами в nfqws2 начинает работу только после "
            "определения хоста; для SYN нужен --ipcache-hostname"
        )

    # nfqws1 применял fooling только к фейкам. Реальные сегменты
    # multisplit/multidisorder переносим без fooling-параметров.
    data_actions = [action for action in actions if action != "syndata"]

    def emit_blocks(
        blocks: list[tuple[str, str, list[str]]],
        filter_l7: str,
        kinds_label: str,
    ) -> None:
        lua_blocks: list[tuple[str, list[str]]] = []
        for payload_kind, payload, fake_blobs in blocks:
            lua_actions = build_actions(
                data_actions,
                payload_kind,
                fake_blobs,
                ctx,
                registry,
                warnings,
                label,
            )
            if lua_actions:
                lua_blocks.append((payload, lua_actions))

        prefix_actions: list[str] = []
        if profile.protocol == "tcp":
            if wssize_action:
                prefix_actions.append(wssize_action)
            if "syndata" in actions:
                prefix_actions.extend(
                    build_actions(
                        ["syndata"],
                        "unknown_tcp",
                        fake_unknown,
                        ctx,
                        registry,
                        warnings,
                        label,
                    )
                )

        if not prefix_actions and not lua_blocks:
            return

        tokens = list(base_tokens)
        if filter_l7:
            tokens.append(f"--filter-l7={filter_l7}")
        if range_value:
            tokens.append(f"--out-range={range_value}")
        tokens.extend(f"--lua-desync={action}" for action in prefix_actions)
        for payload, lua_actions in lua_blocks:
            tokens.append(f"--payload={payload}")
            tokens.extend(f"--lua-desync={action}" for action in lua_actions)

        comment = (
            f"Профиль {profile.index}: {profile.protocol.upper()} "
            f"{profile.ports} ({kinds_label})"
        )
        lines.append(StrategyLine(tokens=tokens, comment=comment))

    if profile.protocol == "udp":
        if "syndata" in actions:
            warnings.append(f"{label}: syndata применима только к TCP и пропущена")
        if wssize_action:
            warnings.append(f"{label}: wssize применима только к TCP и пропущена")

        # QUIC.
        if "quic" in source_l7_set or (not source_l7_set and "443" in profile.ports.split(",")):
            emit_blocks([("quic", "quic_initial", fake_quic)], "quic", "quic")

        # Discord/STUN.
        if "discord" in source_l7_set or "stun" in source_l7_set:
            if fake_discord and fake_stun and fake_discord == fake_stun:
                emit_blocks(
                    [("discord", "discord_ip_discovery,stun", fake_discord)],
                    "discord,stun",
                    "discord+stun",
                )
            else:
                if "discord" in source_l7_set:
                    emit_blocks(
                        [("discord", "discord_ip_discovery", fake_discord)],
                        "discord",
                        "discord",
                    )
                if "stun" in source_l7_set:
                    emit_blocks([("stun", "stun", fake_stun)], "stun", "stun")

        # Unknown UDP (в том числе профили с any-protocol).
        if "unknown" in source_l7_set:
            emit_blocks(
                [("unknown_udp", "unknown", fake_unknown_udp)],
                "unknown",
                "unknown",
            )

        # Если filter-l7 не задан и порт не 443 — пробуем unknown/GameFilter.
        if not source_l7_set and "443" not in profile.ports.split(","):
            if any_protocol:
                emit_blocks(
                    [("unknown_udp", "all", fake_unknown_udp)],
                    "",
                    "any-protocol",
                )
            else:
                warnings.append(f"{label}: UDP-профиль без filter-l7 и без порта 443 не распознан")

        return lines

    # TCP.

    # Если в исходном профиле был явный --filter-l7, сохраняем его.
    # Если его не было, не ограничиваем профиль по L7: действия всё равно
    # ограничены блоками --payload, а на SYN должен попадать syndata/wssize.
    if source_l7_set:
        blocks: list[tuple[str, str, list[str]]] = []
        if "http" in source_l7_set:
            blocks.append(("http", "http_req", fake_http))
        if "tls" in source_l7_set:
            blocks.append(("tls", "tls_client_hello", fake_tls))
        if "unknown" in source_l7_set:
            blocks.append(("unknown_tcp", "unknown", fake_unknown))

        if not blocks and "syndata" not in actions and not wssize_action:
            warnings.append(
                f"{label}: TCP-профиль с filter-l7={source_l7} не распознан, профиль пропущен"
            )
            return lines

        emit_blocks(blocks, source_l7, source_l7)
        return lines

    # Без filter-l7 nfqws1 обрабатывал все известные протоколы на этих портах:
    # HTTP-запросы и TLS ClientHello. Порт не имеет значения, поэтому блоки
    # добавляем всегда — действия выполнятся только при совпадении payload.
    blocks: list[tuple[str, str, list[str]]] = [
        ("http", "http_req", fake_http),
        ("tls", "tls_client_hello", fake_tls),
    ]
    kinds = ["http", "tls"]

    if any_protocol:
        blocks.append(("unknown_tcp", "unknown", fake_unknown))
        kinds.append("unknown")

    emit_blocks(blocks, "", ",".join(kinds))
    return lines


# -----------------------------------------------------------------------------
# Нативные стратегии zapret2 (winws2.exe из новых версий Flowseal)
# -----------------------------------------------------------------------------

def is_native_zapret2(text: str) -> bool:
    return bool(
        re.search(r"winws2\.exe", text, re.IGNORECASE)
        or "--lua-desync" in text
        or "--wf-tcp-out" in text
        or "--wf-udp-out" in text
    )


def load_flowseal_youtube_ws_vars(source: Path, warnings: list[str]) -> dict[str, str]:
    """Раскрывает %YoutubeWS*% из service.bat и utils/youtube_ws.enabled."""
    modes = dict(FLOWSEAL_YOUTUBE_WS_MODES)
    options_base = FLOWSEAL_YOUTUBE_WS_OPTIONS
    profile_template = FLOWSEAL_YOUTUBE_WS_PROFILE

    service_path = source.parent / "service.bat"
    if service_path.is_file():
        try:
            service_text = (
                service_path.read_text(encoding="utf-8-sig", errors="replace")
                .replace("\r\n", "\n")
                .replace("\r", "\n")
            )
        except OSError:
            service_text = ""

        for match in re.finditer(
            r'(?im)^\s*call\s+:youtube_ws_mode\s+([A-Za-z0-9_-]+)'
            r'(?:\s+"([^"]*)")?(?:\s+"([^"]*)")?\s*$',
            service_text,
        ):
            name = match.group(1).lower()
            modes[name] = (match.group(2) or "", match.group(3) or "")

        options_prefix = 'set "YoutubeWSOptions='
        profile_prefix = 'set "YoutubeWSProfile='
        for line in service_text.splitlines():
            stripped = line.strip()
            lower = stripped.lower()
            if lower.startswith(options_prefix.lower()) and stripped.endswith('"'):
                options_base = stripped[len(options_prefix):-1]
            elif lower.startswith(profile_prefix.lower()) and stripped.endswith('"'):
                profile_template = stripped[len(profile_prefix):-1]

    mode = "ws-disorder"
    ws_file = source.parent / "utils" / "youtube_ws.enabled"
    if ws_file.is_file():
        try:
            ws_text = ws_file.read_text(encoding="utf-8-sig", errors="replace")
        except OSError:
            ws_text = ""
        match = re.search(r"mode=([A-Za-z0-9_-]+)", ws_text, re.IGNORECASE)
        if match:
            mode = match.group(1).lower()

    if mode not in modes:
        warnings.append(
            f"неизвестный режим YouTube WS {mode!r} в {ws_file}; используется ws-disorder"
        )
        mode = "ws-disorder"

    if mode == "disabled":
        return {
            "%YoutubeWSOptions%": "",
            "%YoutubeWSProfile%": "",
            "%YoutubeWSActions%": "",
            "%YoutubeWSExtra%": "",
        }

    actions, extra = modes[mode]
    if "%YoutubeWSExtra%" in options_base:
        options = options_base.replace("%YoutubeWSExtra%", extra)
    elif extra:
        options = f"{options_base} {extra}".strip()
    else:
        options = options_base

    profile = (
        profile_template.replace("%YoutubeWSActions%", actions)
        .replace("%YoutubeWSExtra%", extra)
    )
    return {
        "%YoutubeWSOptions%": options,
        "%YoutubeWSProfile%": profile,
        "%YoutubeWSActions%": actions,
        "%YoutubeWSExtra%": extra,
    }


def expand_native_bat_variables(body: str, source: Path, warnings: list[str]) -> str:
    lower_body = body.lower()
    if any(
        var in lower_body
        for var in (
            "%youtubewsoptions%",
            "%youtubewsprofile%",
            "%youtubewsactions%",
            "%youtubewsextra%",
        )
    ):
        for key, value in load_flowseal_youtube_ws_vars(source, warnings).items():
            body = re.sub(
                re.escape(key),
                lambda _match, value=value: value,
                body,
                flags=re.IGNORECASE,
            )

    replacements = {
        "%BIN%": "bin/",
        "%LISTS%": "lists/",
        "%LUA%": "lua/",
        "%GameFilterTCP%": GAMEFILTER_MARKER,
        "%GameFilterUDP%": GAMEFILTER_MARKER,
        "%GameFilter%": GAMEFILTER_MARKER,
        "%~dp0": "",
    }
    for key, value in replacements.items():
        body = re.sub(
            re.escape(key),
            lambda _match, value=value: value,
            body,
            flags=re.IGNORECASE,
        )
    return body


def strip_gamefilter_marker(value: str) -> tuple[str, bool]:
    had_marker = GAMEFILTER_MARKER in value
    if had_marker:
        value = value.replace(GAMEFILTER_MARKER, "")
    parts = [part.strip() for part in value.split(",") if part.strip()]
    return ",".join(parts), had_marker


def load_native_blob_map(repo_dir: Path, zapret_dir: Path) -> dict[str, str]:
    mapping = dict(NATIVE_BLOB_FILES)
    for base in (repo_dir, zapret_dir):
        blobs_lua = base / "lua" / "blobs.lua"
        if not blobs_lua.is_file():
            continue
        try:
            text = blobs_lua.read_text(encoding="utf-8-sig", errors="replace")
        except OSError:
            continue
        for match in re.finditer(
            r'([A-Za-z_][A-Za-z0-9_]*)\s*=\s*"([^"]+\.bin)"', text
        ):
            mapping[match.group(1)] = match.group(2)
    return mapping


def normalize_native_lua_path(value: str, zapret_dir: Path) -> str:
    value = value.strip().strip('"').replace("\\", "/")
    value = value.replace("%LUA%", "lua/").replace("%BIN%", "bin/").replace(
        "%LISTS%", "lists/"
    )
    value = re.sub(r"^%~dp0", "", value)
    value = re.sub(r"/{2,}", "/", value)
    while value.startswith("./"):
        value = value[2:]
    # Flowseal запускает winws2 из каталога bin/, поэтому ..\lua\foo.lua
    # указывает на lua/foo.lua относительно корня стратегий.
    value = re.sub(r"^(?:\.\./)+lua/", "lua/", value)
    if os.path.isabs(value):
        try:
            value = Path(value).resolve().relative_to(zapret_dir.resolve()).as_posix()
        except ValueError:
            pass
    if "/" not in value:
        value = f"lua/{value}"
    return value


def parse_native_blob_spec(value: str, zapret_dir: Path) -> str:
    value = value.strip().strip('"')
    if value.lower().startswith("0x"):
        return value
    if value.startswith("@"):
        return "@" + normalize_path(value[1:], zapret_dir, "bin")
    return "@" + normalize_path(value, zapret_dir, "bin")


def convert_native_file(
    source: Path,
    zapret_dir: Path,
    warnings: list[str],
    lua_dir: Optional[Path] = None,
    text: Optional[str] = None,
) -> Strategy:
    if text is None:
        text = read_bat(source)

    match = WINWS_RE.search(text)
    if not match:
        raise ValueError("в файле не найдена команда winws2.exe")
    body = match.group(1)
    if not body.strip():
        raise ValueError("после winws2.exe нет аргументов")

    expanded = expand_native_bat_variables(body, source, warnings)
    tokens = tokenize_cmd(expanded)
    if not tokens:
        raise ValueError("после winws2.exe нет аргументов")

    raw_segments: list[list[str]] = []
    current: list[str] = []
    for token in tokens:
        if token == "--new":
            raw_segments.append(current)
            current = []
        else:
            current.append(token)
    raw_segments.append(current)

    blob_map = load_native_blob_map(source.parent, zapret_dir)
    blob_entries: dict[str, str] = {}
    global_lua_tokens: list[str] = []
    kept_lua_files: list[Path] = []
    inline_lua_texts: list[str] = []
    warned_blobs: set[str] = set()

    tcp_ports = ""
    udp_ports = ""
    global_game_filter = False
    windows_filter_warning = False
    segments: list[tuple[int, str, list[str]]] = []

    def handle_lua_init(value: str, raw_index: int) -> Optional[str]:
        raw = value.strip()
        if not raw.startswith("@"):
            inline_lua_texts.append(raw)
            return f"--lua-init={raw}"

        raw_path = raw[1:].strip().strip('"')
        norm = normalize_native_lua_path(raw_path, zapret_dir)
        base_name = Path(norm).name.lower()
        if base_name == "blobs.lua":
            # Содержимое blobs.lua переносится в ZAPRET2_BLOBS.
            return None

        path = zapret_dir / norm
        if not path.is_file():
            if base_name in {"zapret-lib.lua", "zapret-antidpi.lua"}:
                warnings.append(
                    f"профиль {raw_index}: {norm} не найден в {zapret_dir}; "
                    "используется версия из zapret2-latest/lua"
                )
            else:
                warnings.append(
                    f"профиль {raw_index}: Lua-файл {norm} не найден в {zapret_dir} — "
                    "--lua-init пропущен"
                )
            return None

        resolved = path.resolve()
        if resolved not in kept_lua_files:
            kept_lua_files.append(resolved)
        return f"--lua-init=@{norm}"

    for raw_index, raw_tokens in enumerate(raw_segments, start=1):
        out: list[str] = []
        skip_gamefilter_profile = False
        profile_had_gamefilter = False
        profile_name = ""
        template_name = ""
        seen_option_tokens: set[str] = set()
        token_index = 0

        while token_index < len(raw_tokens):
            token = raw_tokens[token_index]
            token_index += 1

            unresolved = UNRESOLVED_VAR_RE.search(token)
            if unresolved:
                warning = (
                    f"профиль {raw_index}: нераскрытая переменная {unresolved.group(0)} — "
                    f"токен {token!r} пропущен"
                )
                if warning not in warnings:
                    warnings.append(warning)
                continue

            parsed = parse_option(token)
            if parsed is None:
                out.append(token)
                continue

            key, value = parsed

            # Повтор одного и того же --ipcache-* возникает при раскрытии
            # переменных Flowseal (например, --ipcache-hostname=1 в
            # %YoutubeWSOptions% и явно в том же профиле). Оставляем один.
            if key in {"--ipcache-hostname", "--ipcache-lifetime"}:
                if token in seen_option_tokens:
                    continue
                seen_option_tokens.add(token)

            if key in {"--filter-tcp", "--filter-udp"}:
                separate_value = False
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    value = raw_tokens[token_index]
                    token_index += 1
                    separate_value = True
                if value is None:
                    out.append(token)
                    continue
                cleaned, had_marker = strip_gamefilter_marker(value)
                if had_marker:
                    profile_had_gamefilter = True
                    if not cleaned:
                        skip_gamefilter_profile = True
                    else:
                        out.append(f"{key}={cleaned}")
                elif separate_value:
                    out.append(f"{key}={value}")
                else:
                    out.append(token)
                continue

            if key in NATIVE_PORT_KEYS:
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    value = raw_tokens[token_index]
                    token_index += 1
                if value is None:
                    warnings.append(
                        f"профиль {raw_index}: {key} без значения пропущен"
                    )
                    continue
                cleaned, had_marker = strip_gamefilter_marker(value)
                if had_marker:
                    global_game_filter = True
                if cleaned:
                    if "tcp" in key:
                        tcp_ports = merge_ports([tcp_ports, cleaned])
                    else:
                        udp_ports = merge_ports([udp_ports, cleaned])
                continue

            # Остальные --wf-* относятся к WinDivert-фильтру winws2. На Linux
            # nfqws2 получает пакеты через nftables/iptables и таких опций не
            # имеет, поэтому переносить их в ZAPRET2_ARGS нельзя.
            if key and key.startswith("--wf-"):
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    token_index += 1
                if not windows_filter_warning:
                    windows_filter_warning = True
                    warnings.append(
                        f"профиль {raw_index}: Windows-специфичная опция {key} "
                        "пропущена (nfqws2 на Linux не использует WinDivert-фильтр)"
                    )
                continue

            if key == "--blob":
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    value = raw_tokens[token_index]
                    token_index += 1
                if not value:
                    warnings.append(f"профиль {raw_index}: --blob без значения пропущен")
                    continue
                name, sep, spec = value.partition(":")
                if not sep or not name or not spec:
                    warnings.append(
                        f"профиль {raw_index}: некорректный --blob={value!r} пропущен"
                    )
                    continue
                spec = parse_native_blob_spec(spec, zapret_dir)
                if name in blob_entries:
                    if blob_entries[name] != spec:
                        warnings.append(
                            f"профиль {raw_index}: блоб {name} объявлен повторно "
                            f"({blob_entries[name]} вместо {spec}); оставлено первое объявление"
                        )
                    continue
                blob_entries[name] = spec
                continue

            if key == "--lua-init":
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    value = raw_tokens[token_index]
                    token_index += 1
                if not value:
                    warnings.append(
                        f"профиль {raw_index}: --lua-init без значения пропущен"
                    )
                    continue
                lua_token = handle_lua_init(value, raw_index)
                if lua_token and lua_token not in global_lua_tokens:
                    global_lua_tokens.append(lua_token)
                continue

            if key == "--name":
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    value = raw_tokens[token_index]
                    token_index += 1
                profile_name = (value or "").strip()
                continue

            if key == "--template":
                token_to_keep = token
                if value is None and token_index < len(raw_tokens) and not raw_tokens[token_index].startswith("--"):
                    value = raw_tokens[token_index]
                    token_index += 1
                    token_to_keep = f"{key}={value}"
                template_name = (value or "").strip()
                out.append(token_to_keep)
                continue

            out.append(token)

        if skip_gamefilter_profile:
            warnings.append(
                f"профиль {raw_index}: состоит только из GameFilter-портов, "
                "zapret2 не поддерживает GameFilter — профиль пропущен"
            )
            continue
        if profile_had_gamefilter:
            warnings.append(
                f"профиль {raw_index}: порты GameFilter удалены — "
                "zapret2 не поддерживает GameFilter"
            )
        if not out:
            continue

        if profile_name:
            comment = f"Профиль {raw_index}: {profile_name}"
        elif template_name:
            comment = f"Шаблон {raw_index}: {template_name}"
        else:
            comment = f"Профиль {raw_index}"
        segments.append((raw_index, comment, out))

    if global_game_filter:
        warnings.append(
            "из глобальных --wf-tcp/--wf-udp (--wf-tcp-out/--wf-udp-out) удалены "
            "порты GameFilter — zapret2 не поддерживает GameFilter"
        )

    # Глобальные Lua-переменные, объявленные inline через --lua-init
    # (например, zero256=string.rep(...)), не требуют --blob.
    inline_lua_globals: set[str] = set()
    for lua_text in inline_lua_texts:
        for match_var in re.finditer(
            r"\b([A-Za-z_][A-Za-z0-9_]*)\s*=(?!=)", lua_text
        ):
            inline_lua_globals.add(match_var.group(1))

    # Какие функции определены в Lua-файлах, которые будут загружены.
    available_functions: set[str] = set()
    lua_texts: list[str] = list(inline_lua_texts)
    if lua_dir and lua_dir.is_dir():
        # Сервис автоматически подключает только эти две библиотеки из
        # zapret2-latest/lua; остальные файлы каталога не загружаются.
        for lua_name in ("zapret-lib.lua", "zapret-antidpi.lua"):
            lua_file = lua_dir / lua_name
            if not lua_file.is_file():
                continue
            try:
                lua_texts.append(lua_file.read_text(encoding="utf-8", errors="replace"))
            except OSError:
                pass
    for lua_file in kept_lua_files:
        try:
            lua_texts.append(lua_file.read_text(encoding="utf-8", errors="replace"))
        except OSError:
            pass
    for lua_text in lua_texts:
        for match_fn in re.finditer(
            r"function\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", lua_text
        ):
            available_functions.add(match_fn.group(1))

    missing_actions: set[str] = set()
    filtered_segments: list[tuple[int, str, list[str]]] = []
    for raw_index, comment, seg_tokens in segments:
        cleaned_tokens: list[str] = []
        for token in seg_tokens:
            parsed = parse_option(token)
            if parsed and parsed[0] == "--lua-desync" and parsed[1]:
                action = parsed[1].split(":", 1)[0]
                if action not in available_functions:
                    if action not in missing_actions:
                        missing_actions.add(action)
                        warnings.append(
                            f"профиль {raw_index}: действие --lua-desync={action} "
                            "отсутствует в доступных Lua-файлах и пропущено"
                        )
                    continue
            if any(ch.isspace() for ch in token):
                warnings.append(
                    f"профиль {raw_index}: токен {token!r} содержит пробел и не может "
                    "быть передан через ZAPRET2_ARGS — пропущен"
                )
                continue
            cleaned_tokens.append(token)
        if cleaned_tokens:
            filtered_segments.append((raw_index, comment, cleaned_tokens))

    if not filtered_segments:
        raise ValueError("не удалось создать ни одного профиля nfqws2")

    def register_blob_ref(name: str, raw_index: int) -> None:
        name = name.strip()
        if not name or name.lower().startswith("0x"):
            return
        if name in BUILTIN_BLOBS or name in blob_entries or name in inline_lua_globals:
            return
        filename = blob_map.get(name)
        if not filename:
            if name not in warned_blobs:
                warned_blobs.add(name)
                warnings.append(
                    f"профиль {raw_index}: блоб {name!r} не найден в blobs.lua "
                    "и не объявлен через --blob"
                )
            return
        path = f"bin/{filename}"
        if not (zapret_dir / path).is_file() and name not in warned_blobs:
            warned_blobs.add(name)
            warnings.append(
                f"профиль {raw_index}: файл блоба {name} не найден: {path}"
            )
        blob_entries[name] = "@" + path

    for raw_index, _comment, seg_tokens in filtered_segments:
        for token in seg_tokens:
            parsed = parse_option(token)
            if not parsed or parsed[0] != "--lua-desync" or not parsed[1]:
                continue
            for part in parsed[1].split(":")[1:]:
                if "=" not in part:
                    continue
                arg_key, arg_value = part.split("=", 1)
                if arg_key not in NATIVE_BLOB_ARG_KEYS:
                    continue
                arg_value = arg_value.strip()
                if (
                    arg_value in blob_map
                    or arg_value in blob_entries
                    or arg_value in BUILTIN_BLOBS
                    or arg_value.lower().startswith("0x")
                ):
                    register_blob_ref(arg_value, raw_index)
                elif "," in arg_value:
                    for item in arg_value.split(","):
                        register_blob_ref(item, raw_index)
                else:
                    register_blob_ref(arg_value, raw_index)

    for name, spec in blob_entries.items():
        if spec.startswith("@") and name not in warned_blobs:
            path = spec[1:]
            if not (zapret_dir / path).is_file():
                warned_blobs.add(name)
                warnings.append(f"блоб {name}: файл не найден: {path}")

    def collect_filter_ports(filter_key: str) -> str:
        found: list[str] = []
        for _raw_index, _comment, seg_tokens in filtered_segments:
            for token in seg_tokens:
                parsed = parse_option(token)
                if parsed and parsed[0] == filter_key and parsed[1]:
                    found.append(parsed[1])
        return merge_ports(found)

    if not tcp_ports:
        tcp_ports = collect_filter_ports("--filter-tcp")
    if not udp_ports:
        udp_ports = collect_filter_ports("--filter-udp")
    if not tcp_ports and not udp_ports:
        raise ValueError("не удалось определить порты TCP/UDP для стратегии")

    strategy = Strategy(
        source=source,
        tcp_ports=tcp_ports,
        udp_ports=udp_ports,
        blobs=list(blob_entries.items()),
        warnings=warnings,
        is_native=True,
    )
    for index, (_raw_index, comment, seg_tokens) in enumerate(filtered_segments):
        if index > 0:
            strategy.lines.append(StrategyLine(tokens=["--new"]))
        line_tokens = list(seg_tokens)
        if index == 0 and global_lua_tokens:
            line_tokens = list(global_lua_tokens) + line_tokens
        strategy.lines.append(StrategyLine(tokens=line_tokens, comment=comment))
    return strategy


# -----------------------------------------------------------------------------
# Сборка стратегии
# -----------------------------------------------------------------------------

def convert_file(
    source: Path,
    zapret_dir: Path,
    warnings: list[str],
    lua_dir: Optional[Path] = None,
) -> Strategy:
    text = read_bat(source)
    if is_native_zapret2(text):
        return convert_native_file(
            source, zapret_dir, warnings, lua_dir=lua_dir, text=text
        )

    global_tcp, global_udp, profiles = parse_bat(source, warnings)
    registry = BlobRegistry(zapret_dir, warnings)
    strategy = Strategy(source=source, tcp_ports=global_tcp, udp_ports=global_udp)

    if not profiles:
        raise ValueError("в .bat не найдено ни одного пригодного профиля")

    valueless_ok = {"--dpi-desync-any-protocol"}

    for profile in profiles:
        for key, value in profile.options:
            if key not in KNOWN_KEYS:
                warnings.append(f"профиль {profile.index}: опция {key} не поддерживается и пропущена")
            elif value is None and key not in valueless_ok:
                warnings.append(f"профиль {profile.index}: опция {key} без значения пропущена")

        lines = convert_profile(profile, registry, zapret_dir, warnings)
        if not lines:
            warnings.append(f"профиль {profile.index}: не создано ни одного профиля zapret2")
            continue

        for line in lines:
            if strategy.lines:
                strategy.lines.append(StrategyLine(tokens=["--new"]))
            strategy.lines.append(line)

    if not strategy.lines:
        raise ValueError("не удалось создать ни одного профиля nfqws2")

    strategy.blobs = registry.entries
    strategy.warnings = warnings
    return strategy


# -----------------------------------------------------------------------------
# Запись .nfqws2
# -----------------------------------------------------------------------------

def bash_dq(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("$", "\\$")
        .replace("`", "\\`")
    )
    return f'"{escaped}"'


def render_strategy(strategy: Strategy, source_display: str) -> str:
    lines: list[str] = []
    title = strategy.source.stem
    lines.append("# =============================================================================")
    lines.append(f"# zapret2 strategy: {title}")
    lines.append("# =============================================================================")
    if strategy.is_native:
        lines.append(
            f"# Автоматически сконвертировано из {source_display} "
            "(нативная стратегия zapret2 / winws2)"
        )
    else:
        lines.append(f"# Автоматически сконвертировано из {source_display}")
    lines.append("# Конвертер: convert_zapret1_to_zapret2.py")
    lines.append("#")
    lines.append(
        "# Пути bin/ и lists/ (а для нативных стратегий также lua/) "
        "указываются относительно каталога zapret-latest."
    )
    if strategy.warnings:
        lines.append("#")
        lines.append("# Предупреждения конвертера:")
        for warning in strategy.warnings:
            lines.append(f"#   - {warning}")
    lines.append("# =============================================================================")
    lines.append("")

    lines.append(f"ZAPRET2_TCP_PORTS={bash_dq(strategy.tcp_ports)}")
    lines.append(f"ZAPRET2_UDP_PORTS={bash_dq(strategy.udp_ports)}")
    lines.append("")

    if strategy.blobs:
        lines.append("ZAPRET2_BLOBS=(")
        for name, spec in strategy.blobs:
            lines.append(f"    {bash_dq(f'{name}:{spec}')}")
        lines.append(")")
    else:
        lines.append("ZAPRET2_BLOBS=()")
    lines.append("")

    lines.append("ZAPRET2_ARGS=(")
    for line in strategy.lines:
        if line.comment:
            lines.append(f"    # {line.comment}")
        if line.tokens == ["--new"]:
            lines.append("    --new")
        else:
            tokens = " ".join(line.tokens)
            lines.append(f"    {bash_dq(tokens)}")
    lines.append(")")
    lines.append("")
    return "\n".join(lines)


# -----------------------------------------------------------------------------
# Синхронизация runtime-ресурсов
# -----------------------------------------------------------------------------

def strategy_asset_paths(strategy: Strategy) -> list[str]:
    """Возвращает относительные пути Lua-файлов и блобов из стратегии."""
    assets: list[str] = []
    seen: set[str] = set()

    def add(raw_path: str) -> None:
        rel = raw_path.strip().strip('"').replace("\\", "/")
        while rel.startswith("./"):
            rel = rel[2:]
        if not rel or rel.startswith("/") or rel.lower().startswith("0x"):
            return
        if re.match(r"^[A-Za-z]:/", rel):
            return
        if ".." in Path(rel).parts:
            return
        rel = Path(rel).as_posix()
        if rel not in seen and rel != ".":
            seen.add(rel)
            assets.append(rel)

    for line in strategy.lines:
        for token in line.tokens:
            parsed = parse_option(token)
            if not parsed or parsed[0] != "--lua-init" or not parsed[1]:
                continue
            value = parsed[1].strip()
            if value.startswith("@"):
                add(value[1:])

    for _name, spec in strategy.blobs:
        spec = spec.strip()
        if spec.startswith("@"):
            add(spec[1:])

    return assets


def sync_runtime_assets(
    strategy: Strategy,
    source_dir: Path,
    runtime_dir: Path,
    warnings: list[str],
    copy_missing: bool = True,
) -> list[str]:
    """
    Копирует отсутствующие Lua-файлы и блобы из каталога исходных ресурсов
    в каталог, относительно которого сервис запускает nfqws2 (zapret-latest).

    Существующие файлы не перезаписываются. При различии содержимого
    выводится предупреждение.
    """
    assets = strategy_asset_paths(strategy)
    if not assets:
        return []

    try:
        same_dir = source_dir.resolve() == runtime_dir.resolve()
    except OSError:
        same_dir = source_dir == runtime_dir
    if same_dir:
        return []

    if not runtime_dir.is_dir():
        warnings.append(
            f"каталог ресурсов {runtime_dir} не найден — Lua-файлы и блобы "
            "не синхронизированы"
        )
        return []

    copied: list[str] = []
    warned_difference: set[str] = set()
    for rel in assets:
        src = source_dir / rel
        dst = runtime_dir / rel
        if not src.is_file():
            # Об отсутствии в исходном каталоге уже предупредил конвертер.
            continue
        if dst.exists():
            if dst.is_file():
                try:
                    same = filecmp.cmp(src, dst, shallow=False)
                except OSError:
                    same = False
                if not same and rel not in warned_difference:
                    warned_difference.add(rel)
                    warnings.append(
                        f"ресурс {rel} уже есть в {runtime_dir} и отличается от "
                        f"исходного ({source_dir}) — существующий файл не перезаписан"
                    )
            else:
                warnings.append(
                    f"ресурс {rel}: путь {dst} существует, но не является файлом — "
                    "не перезаписан"
                )
            continue

        if not copy_missing:
            warnings.append(
                f"ресурс {rel} отсутствует в {runtime_dir} "
                "(синхронизация отключена через --no-sync-assets)"
            )
            continue

        try:
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
            copied.append(rel)
        except OSError as exc:
            warnings.append(f"не удалось скопировать ресурс {rel} в {runtime_dir}: {exc}")

    return copied


# -----------------------------------------------------------------------------
# Проверка nfqws2 --dry-run
# -----------------------------------------------------------------------------

def validate_strategy(
    strategy: Strategy,
    nfqws2: Path,
    lua_dir: Path,
    zapret_dir: Path,
) -> tuple[bool, str]:
    if not nfqws2.is_file():
        return True, f"nfqws2 не найден ({nfqws2}), проверка пропущена"

    lib = lua_dir / "zapret-lib.lua"
    antidpi = lua_dir / "zapret-antidpi.lua"
    if not lib.is_file() or not antidpi.is_file():
        return True, f"Lua-библиотеки не найдены ({lua_dir}), проверка пропущена"

    command = [
        str(nfqws2),
        "--dry-run",
        "--qnum=220",
        f"--lua-init=@{lib}",
        f"--lua-init=@{antidpi}",
    ]
    for name, spec in strategy.blobs:
        command.append(f"--blob={name}:{spec}")
    for line in strategy.lines:
        command.extend(line.tokens)

    try:
        with tempfile.TemporaryDirectory(prefix="zapret2-validate-") as tmp:
            sandbox = Path(tmp)
            # Повторяем структуру каталога стратегий, но lists/ собираем из
            # симлинков и пустых пользовательских файлов, чтобы не менять
            # исходный каталог.
            for entry in zapret_dir.iterdir():
                if entry.name == "lists":
                    continue
                try:
                    (sandbox / entry.name).symlink_to(
                        entry, target_is_directory=entry.is_dir()
                    )
                except OSError:
                    pass

            src_lists = zapret_dir / "lists"
            if src_lists.is_dir():
                dst_lists = sandbox / "lists"
                dst_lists.mkdir()
                for entry in src_lists.iterdir():
                    try:
                        (dst_lists / entry.name).symlink_to(
                            entry, target_is_directory=entry.is_dir()
                        )
                    except OSError:
                        pass
                for user_file in SERVICE_USER_LIST_FILES:
                    target = dst_lists / user_file
                    if not target.exists():
                        target.write_text("", encoding="utf-8")

            result = subprocess.run(
                command,
                cwd=str(sandbox),
                text=True,
                capture_output=True,
                timeout=120,
                check=False,
            )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return False, f"не удалось запустить nfqws2: {exc}"

    if result.returncode == 0:
        return True, "nfqws2 --dry-run: OK"

    output = (result.stdout + "\n" + result.stderr).strip()
    return False, f"nfqws2 --dry-run завершился с кодом {result.returncode}:\n{output}"


# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------

def default_output_path(source: Path, output_dir: Path) -> Path:
    return output_dir / (source.stem + ".nfqws2")


def resolve_resource_dir(
    source: Path,
    explicit_zapret_dir: Optional[Path],
    fallback: Path,
) -> Path:
    """Находит каталог с bin/ и lists/ рядом с .bat или берёт --zapret-dir."""
    if explicit_zapret_dir is not None:
        return explicit_zapret_dir
    candidate = source.resolve().parent
    if (candidate / "bin").is_dir() and (candidate / "lists").is_dir():
        return candidate
    return fallback


def collect_sources(args: argparse.Namespace) -> list[Path]:
    if args.all:
        sources = sorted(
            path
            for path in args.input_dir.glob("*.bat")
            if path.name.lower() not in {"service.bat"}
        )
        if not sources:
            raise ValueError(f"в {args.input_dir} не найдено .bat-файлов")
        return sources

    if not args.inputs:
        raise ValueError("укажите .bat-файл или используйте --all")

    return [Path(item) for item in args.inputs]


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Конвертация стратегий zapret1 (winws) и zapret2 (winws2) в .nfqws2",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Примеры:\n"
            "  %(prog)s \"zapret-latest/general (FAKE_TLS_AUTO_ALT3).bat\"\n"
            "  %(prog)s --all\n"
            "  %(prog)s --all --input-dir ../zapret-discord-youtube-new\n"
            "  %(prog)s -o /tmp/strategy.nfqws2 custom-strategies/general_SIMPLE_FAKE.bat\n"
        ),
    )
    parser.add_argument("inputs", nargs="*", help="входные .bat-файлы")
    parser.add_argument(
        "-a",
        "--all",
        action="store_true",
        help="конвертировать все .bat из --input-dir",
    )
    parser.add_argument(
        "--input-dir",
        type=Path,
        default=Path("zapret-latest"),
        help="каталог с .bat для --all (по умолчанию: zapret-latest)",
    )
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        help="выходной файл (только для одного входного файла)",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=Path("generated-strategies"),
        help="каталог для результатов (по умолчанию: generated-strategies)",
    )
    parser.add_argument(
        "--zapret-dir",
        type=Path,
        default=None,
        help="каталог с bin/, lists/ (и lua/ для winws2-стратегий); по умолчанию "
        "берётся каталог входного .bat, если там есть bin/ и lists/, иначе zapret-latest",
    )
    parser.add_argument(
        "--runtime-dir",
        type=Path,
        default=Path("zapret-latest"),
        help="каталог ресурсов, относительно которого запускается nfqws2; в него "
        "копируются отсутствующие Lua-файлы и блобы (по умолчанию: zapret-latest)",
    )
    parser.add_argument(
        "--no-sync-assets",
        action="store_true",
        help="не копировать отсутствующие Lua-файлы и блобы в --runtime-dir",
    )
    parser.add_argument(
        "--nfqws2",
        type=Path,
        default=Path("zapret2-latest/nfqws2"),
        help="путь к nfqws2 для --dry-run (по умолчанию: zapret2-latest/nfqws2)",
    )
    parser.add_argument(
        "--lua-dir",
        type=Path,
        default=Path("zapret2-latest/lua"),
        help="каталог Lua-библиотек zapret2 (по умолчанию: zapret2-latest/lua)",
    )
    parser.add_argument(
        "--no-validate",
        action="store_true",
        help="не запускать nfqws2 --dry-run",
    )
    parser.add_argument(
        "-f",
        "--force",
        action="store_true",
        help="перезаписывать существующий .nfqws2",
    )
    parser.add_argument(
        "-q",
        "--quiet",
        action="store_true",
        help="не печатать предупреждения и подробности",
    )

    args = parser.parse_args(argv)

    if args.output and (args.all or len(args.inputs) != 1):
        parser.error("--output можно использовать только с одним входным файлом")

    try:
        sources = collect_sources(args)
    except ValueError as exc:
        parser.error(str(exc))

    explicit_zapret_dir = args.zapret_dir.resolve() if args.zapret_dir else None
    if explicit_zapret_dir is not None and not explicit_zapret_dir.is_dir():
        parser.error(f"каталог стратегий не найден: {args.zapret_dir}")
    fallback_zapret_dir = Path("zapret-latest").resolve()

    # Пути нужны абсолютными: validate_strategy запускает nfqws2 из каталога
    # стратегий, где относительные пути из корня репозитория не работают.
    args.nfqws2 = args.nfqws2.resolve()
    args.lua_dir = args.lua_dir.resolve()
    args.runtime_dir = args.runtime_dir.resolve()

    failures = 0

    for source in sources:
        if not source.is_file():
            print(f"Ошибка: файл не найден: {source}", file=sys.stderr)
            failures += 1
            continue

        zapret_dir = resolve_resource_dir(
            source, explicit_zapret_dir, fallback_zapret_dir
        )
        if not zapret_dir.is_dir():
            print(
                f"Ошибка: каталог стратегий с bin/ и lists/ не найден: {zapret_dir}",
                file=sys.stderr,
            )
            failures += 1
            continue

        output = args.output or default_output_path(source, args.output_dir)
        if output.exists() and not args.force:
            print(
                f"Ошибка: {output} уже существует. Используйте --force для перезаписи.",
                file=sys.stderr,
            )
            failures += 1
            continue

        warnings: list[str] = []
        try:
            strategy = convert_file(
                source, zapret_dir, warnings, lua_dir=args.lua_dir
            )
        except ValueError as exc:
            print(f"Ошибка: {source}: {exc}", file=sys.stderr)
            failures += 1
            continue

        copied_assets = sync_runtime_assets(
            strategy,
            zapret_dir,
            args.runtime_dir,
            strategy.warnings,
            copy_missing=not args.no_sync_assets,
        )

        if not args.quiet:
            print(f"Конвертация: {source}")
            if strategy.warnings:
                print("  Предупреждения:")
                for warning in strategy.warnings:
                    print(f"    - {warning}")
            if copied_assets:
                print(
                    f"  Ресурсы: скопировано в {args.runtime_dir}: "
                    + ", ".join(copied_assets)
                )

        output.parent.mkdir(parents=True, exist_ok=True)
        rendered = render_strategy(strategy, str(source))
        output.write_text(rendered, encoding="utf-8")

        print(f"  Создано: {output} ({len(strategy.lines)} строк ZAPRET2_ARGS)")

        if not args.no_validate:
            validation_dir = (
                args.runtime_dir if args.runtime_dir.is_dir() else zapret_dir
            )
            ok, message = validate_strategy(
                strategy,
                args.nfqws2,
                args.lua_dir,
                validation_dir,
            )
            print(f"  Проверка: {message}")
            if not ok:
                failures += 1

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
