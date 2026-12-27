#!/usr/bin/env python3
"""Add or replace one release in the Sparkle appcast; the newest release comes first.

  appcast.py APPCAST [--base FEED] --version 1.0.0 --notes notes.md --url https://…/NeatShot-1.0.0.dmg
             --signature 'sparkle:edSignature="…" length="…"' [--minimum-system 14.0]
             [--delta FROM_VERSION URL SIGNATURE …]

Each --delta adds a Sparkle delta update from an earlier version, listed after the DMG's enclosure (the website reads
the first enclosure as the download). The releases already in APPCAST (or in FEED, when given) are kept. Release notes are Markdown with "## Heading", "- item" and paragraph lines; they become the item's HTML description.
"""
import argparse
from email.utils import formatdate
import html
from pathlib import Path
import re

SPARKLE = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
ITEM = re.compile(r'[ \t]*<item>.*?</item>\n?', re.S)


def inline(text):
    text = html.escape(text, quote=False)
    text = re.sub(r'\*\*(.+?)\*\*', r'<strong>\1</strong>', text)
    text = re.sub(r'`(.+?)`', r'<code>\1</code>', text)
    return re.sub(
        r'\[(.+?)\]\((https?://[^)\s]+)\)',
        lambda m: f'<a href="{m.group(2).replace(chr(34), "&quot;").replace(chr(39), "&#x27;")}">{m.group(1)}</a>',
        text,
    )


def notes_html(markdown):
    out, in_list = [], False
    for line in markdown.splitlines():
        line = line.strip()
        item = re.match(r'[-*] (.+)', line)
        if in_list and not item:
            out.append('</ul>')
            in_list = False
        if not line or line.startswith('# '):
            continue  # The item's title already names the version.
        if item:
            if not in_list:
                out.append('<ul>')
                in_list = True
            out.append('<li>' + inline(item.group(1)) + '</li>')
        elif line.startswith('## ') or line.startswith('### '):
            out.append('<h2>' + inline(line.lstrip('#').strip()) + '</h2>')
        else:
            out.append('<p>' + inline(line) + '</p>')
    if in_list:
        out.append('</ul>')
    return '\n'.join(out).replace(']]>', ']]&gt;')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('appcast', type=Path)
    parser.add_argument('--base', type=Path, help='feed whose releases are kept (default: APPCAST)')
    parser.add_argument('--version', required=True)
    parser.add_argument('--notes', type=Path, required=True)
    parser.add_argument('--url', required=True)
    parser.add_argument('--signature', required=True, help='output of sign_update')
    parser.add_argument('--minimum-system', default='14.0')
    parser.add_argument('--title', default='NeatShot')
    parser.add_argument('--feed-link', default='https://neatshot.app/')
    parser.add_argument('--delta', nargs=3, action='append', default=[], metavar=('FROM_VERSION', 'URL', 'SIGNATURE'),
                        help='a delta update from FROM_VERSION, with its sign_update output')
    args = parser.parse_args()

    def signed(output):
        signature = re.search(r'sparkle:edSignature="([^"]+)"', output)
        length = re.search(r'length="(\d+)"', output)
        if not signature or not length:
            parser.error('unexpected sign_update output')
        return signature.group(1), length.group(1)

    signature, length = signed(args.signature)
    deltas = ''
    if args.delta:
        lines = []
        for version, url, output in args.delta:
            delta_signature, delta_length = signed(output)
            lines.append(f'                <enclosure url="{html.escape(url)}" sparkle:deltaFrom="{html.escape(version)}" '
                         f'length="{delta_length}" type="application/octet-stream" sparkle:edSignature="{delta_signature}"/>')
        deltas = '            <sparkle:deltas>\n' + '\n'.join(lines) + '\n            </sparkle:deltas>\n'
    item = f'''        <item>
            <title>{html.escape(args.title)} {args.version}</title>
            <pubDate>{formatdate(usegmt=True)}</pubDate>
            <sparkle:version>{args.version}</sparkle:version>
            <sparkle:shortVersionString>{args.version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{args.minimum_system}</sparkle:minimumSystemVersion>
            <description><![CDATA[
{notes_html(args.notes.read_text())}
            ]]></description>
            <enclosure url="{html.escape(args.url)}" length="{length}" type="application/x-apple-diskimage" sparkle:edSignature="{signature}"/>
{deltas}        </item>
'''
    base = args.base or args.appcast
    existing = base.read_text() if base.exists() else ''
    items = [block for block in ITEM.findall(existing)
             if f'<sparkle:version>{args.version}</sparkle:version>' not in block]
    feed = f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{SPARKLE}">
    <channel>
        <title>{html.escape(args.title)}</title>
        <link>{html.escape(args.feed_link)}</link>
        <description>{html.escape(args.title)} updates</description>
        <language>en</language>
{item}{''.join(items)}    </channel>
</rss>
'''
    args.appcast.parent.mkdir(parents=True, exist_ok=True)
    args.appcast.write_text(feed)
    print(f'{args.appcast}: {1 + len(items)} release(s), newest {args.version}')


if __name__ == '__main__':
    main()
