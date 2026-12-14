#!/usr/bin/env python3
"""Collects public MTProto proxies into the list Soneta falls back to when Telegram is unreachable.

The app reads the list from the proxy-list branch (submodules/ProxyFallback, ProxyFallbackListStore) and
bundles a copy of it (submodules/ProxyFallback/Resources/soneta_proxies.txt). Soneta for Android runs the
same script and publishes the same list; each app falls back to the other's copy. The format is plain text: one tg://proxy link per line, best first; lines that
start with "#" are comments.

The proxies come from public lists that other people keep. This script only drops what is malformed,
duplicated or refuses a TCP connection from here; whether a proxy works from the user's country is
for the app to find out, on the user's own network.

Usage: collect.py OUTPUT [--limit N] [--no-connect]
"""

import argparse
import asyncio
import base64
import binascii
import datetime
import ipaddress
import re
import sys
import time
import urllib.parse
import urllib.request

SOURCES = [
    "https://raw.githubusercontent.com/SoliSpirit/mtproto/master/all_proxies.txt",
    "https://raw.githubusercontent.com/ALIILAPRO/MTProtoProxy/main/mtproto.txt",
    "https://raw.githubusercontent.com/Argh94/Proxy-List/main/MTProto.txt",
    "https://raw.githubusercontent.com/shablin/mtproto-proxy/main/data/valid_proxy.json",
]

LINK = re.compile(r"(?:tg://|https?://(?:t\.me|telegram\.me)/)proxy\?[^\s\"'<>\\]+", re.IGNORECASE)
HOST = re.compile(r"^(?=.{1,253}$)[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")
SECRET = re.compile(r"^(?:[0-9a-f]{32}|dd[0-9a-f]{32}|ee[0-9a-f]{32}(?:[0-9a-f]{2}){1,253})$")

FETCH_TIMEOUT = 30
MAX_SOURCE_BYTES = 8 * 1024 * 1024
CONNECT_TIMEOUT = 5
CONNECT_CONCURRENCY = 64
DEFAULT_LIMIT = 300


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "soneta-proxy-list"})
    with urllib.request.urlopen(request, timeout=FETCH_TIMEOUT) as response:
        return response.read(MAX_SOURCE_BYTES).decode("utf-8", "replace")


def normalize_secret(secret):
    """Returns the secret as lowercase hex, decoding the base64 form some lists use, or None."""
    secret = secret.strip()
    if re.fullmatch(r"[0-9a-fA-F]+", secret):
        secret = secret.lower()
    else:
        try:
            padded = secret + "=" * (-len(secret) % 4)
            secret = base64.urlsafe_b64decode(padded.replace("+", "-").replace("/", "_")).hex()
        except (binascii.Error, ValueError):
            return None
    return secret if SECRET.match(secret) else None


def normalize_host(host):
    host = host.strip().lower().rstrip(".")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return host if HOST.match(host) and not re.fullmatch(r"[0-9.]+", host) else None
    # The app takes IPv4 addresses and host names only; private addresses are of no use to anyone.
    if address.version != 4 or not address.is_global:
        return None
    return host


def parse_link(link):
    """Returns (host, port, secret) for a well-formed MTProto proxy link, or None."""
    query = urllib.parse.parse_qs(urllib.parse.urlsplit(link.replace("&amp;", "&")).query)
    try:
        host = normalize_host(query["server"][0])
        port = int(query["port"][0])
        secret = normalize_secret(query["secret"][0])
    except (KeyError, IndexError, ValueError):
        return None
    if host is None or secret is None or not 0 < port < 65536:
        return None
    return host, port, secret


def secret_rank(secret):
    """Fake TLS ("ee") proxies get through DPI best, then padded ("dd") ones, then plain ones."""
    if secret.startswith("ee"):
        return 0
    if secret.startswith("dd"):
        return 1
    return 2


async def connect_time(host, port):
    start = time.monotonic()
    try:
        _, writer = await asyncio.wait_for(asyncio.open_connection(host, port), CONNECT_TIMEOUT)
    except (OSError, asyncio.TimeoutError):
        return None
    writer.close()
    try:
        await writer.wait_closed()
    except OSError:
        pass
    return time.monotonic() - start


async def connect_times(proxies):
    semaphore = asyncio.Semaphore(CONNECT_CONCURRENCY)

    async def probe(proxy):
        async with semaphore:
            return await connect_time(proxy[0], proxy[1])

    return await asyncio.gather(*(probe(proxy) for proxy in proxies))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("output")
    parser.add_argument("--limit", type=int, default=DEFAULT_LIMIT)
    parser.add_argument("--no-connect", action="store_true", help="skip the TCP connection check")
    args = parser.parse_args()

    # How many sources list each proxy: one that several lists carry has usually lived longer.
    seen = {}
    working_sources = 0
    for url in SOURCES:
        try:
            text = fetch(url)
        except Exception as error:  # A dead source must not take the list down with it.
            print(f"skipping {url}: {error}", file=sys.stderr)
            continue
        working_sources += 1
        found = set()
        for link in LINK.findall(text):
            proxy = parse_link(link)
            if proxy is not None:
                found.add(proxy)
        print(f"{url}: {len(found)} proxies", file=sys.stderr)
        for proxy in found:
            seen[proxy] = seen.get(proxy, 0) + 1
    if working_sources == 0:
        sys.exit("no source could be fetched")

    proxies = list(seen)
    if args.no_connect:
        times = [0.0] * len(proxies)
    else:
        times = asyncio.run(connect_times(proxies))
    alive = [(proxy, t) for proxy, t in zip(proxies, times) if t is not None]
    print(f"{len(alive)} of {len(proxies)} proxies accept connections", file=sys.stderr)
    if not alive:
        sys.exit("no proxy accepts connections")

    alive.sort(key=lambda item: (secret_rank(item[0][2]), -seen[item[0]], item[1]))
    # Several proxies often share a host; one per host spreads the risk of a host being blocked.
    hosts = set()
    lines = []
    for (host, port, secret), _ in alive:
        if host in hosts:
            continue
        hosts.add(host)
        lines.append(f"tg://proxy?server={host}&port={port}&secret={secret}")
        if len(lines) >= args.limit:
            break

    generated = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    with open(args.output, "w", encoding="utf-8") as output:
        output.write("# Soneta proxy list: public MTProto proxies, best first.\n")
        output.write(f"# Generated {generated} by scripts/proxy-list/collect.py.\n")
        output.write("\n".join(lines) + "\n")
    print(f"wrote {len(lines)} proxies to {args.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
