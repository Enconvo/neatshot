import { describe, expect, it } from "vitest";
import { imageSize, limits, matchesType, maxBytes, MB } from "../src/formats.js";
import { strings } from "../src/i18n.js";
import { ID_PATTERN, network, newID, newToken } from "../src/util.js";
import { parseRange } from "../src/viewer.js";
import { jpeg, mp4, png, sizedJPEG, sizedPNG, text } from "./helpers.js";

const ascii = (value) => new Uint8Array([...value].map((c) => c.charCodeAt(0)));

describe("file types", () => {
  it("accepts each allowed format by its first bytes", () => {
    expect(matchesType(png(64), "image/png")).toBe(true);
    expect(matchesType(jpeg(64), "image/jpeg")).toBe(true);
    expect(matchesType(ascii("GIF89a........"), "image/gif")).toBe(true);
    expect(matchesType(ascii("GIF87a........"), "image/gif")).toBe(true);
    expect(matchesType(ascii("RIFF\0\0\0\0WEBPVP8 "), "image/webp")).toBe(true);
    expect(matchesType(mp4(64), "video/mp4")).toBe(true);
    expect(matchesType(ascii("\0\0\0\x14ftypqt  \0\0\0\0"), "video/quicktime")).toBe(true);
    expect(matchesType(ascii("\0\0\0\x08wide\0\0\0\0mdat"), "video/quicktime")).toBe(true);
  });

  it("refuses files that aren't the declared type", () => {
    expect(matchesType(jpeg(64), "image/png")).toBe(false);
    expect(matchesType(text(64), "image/png")).toBe(false);
    expect(matchesType(ascii("<svg xmlns='http://www.w3.org/2000/svg'>"), "image/png")).toBe(false);
    expect(matchesType(ascii("\0\0\0\x18ftypheic\0\0\0\0"), "video/mp4")).toBe(false);
    expect(matchesType(ascii("\0\0\0\x18ftypavif\0\0\0\0"), "video/quicktime")).toBe(false);
    expect(matchesType(new Uint8Array(0), "image/jpeg")).toBe(false);
    expect(matchesType(png(64), "image/svg+xml")).toBe(false);
    expect(matchesType(png(64), "text/html")).toBe(false);
  });

  it("has a size limit per kind, from the vars", () => {
    const defaults = limits({});
    expect(maxBytes("image/png", defaults)).toBe(25 * MB);
    expect(maxBytes("image/gif", defaults)).toBe(50 * MB);
    expect(maxBytes("video/mp4", defaults)).toBe(500 * MB);
    expect(maxBytes("text/html", defaults)).toBe(0);
    expect(maxBytes("constructor", defaults)).toBe(0);
    expect(maxBytes("toString", defaults)).toBe(0);
    expect(maxBytes(["image/png"], defaults)).toBe(0);
    expect(maxBytes("image/png", limits({ MAX_IMAGE_MB: "10" }))).toBe(10 * MB);
    // R2 parts can't be smaller than 5 MiB.
    expect(limits({ PART_MB: "1" }).partBytes).toBe(5 * MB);
    expect(limits({ GLOBAL_GB_PER_DAY: "nonsense" }).globalDayBytes).toBe(50 * 1024 * MB);
  });
});

describe("network grouping", () => {
  it("groups IPv6 addresses by /64 prefix and preserves IPv4", () => {
    expect(network("203.0.113.9")).toBe("203.0.113.9");
    expect(network("::ffff:203.0.113.9")).toBe("203.0.113.9");
    expect(network("::FFFF:203.0.113.9")).toBe("203.0.113.9");
    expect(network("2001:db8:0001:0002::1")).toBe("2001:db8:1:2::/64");
    expect(network("2001:0DB8:1:2:aaaa:bbbb:cccc:dddd")).toBe("2001:db8:1:2::/64");
    expect(network("2001:db8:1:3::1")).toBe("2001:db8:1:3::/64");
    expect(network("2001:db8::")).toBe("2001:db8:0:0::/64");
    expect(network("2001:db8::1")).toBe("2001:db8:0:0::/64");
    expect(network("::1")).toBe("0:0:0:0::/64");
    expect(network("")).toBe("unknown");
    expect(network(null)).toBe("unknown");
  });
});

describe("image sizes", () => {
  const webp = (chunk, body) => new Uint8Array([...ascii("RIFF"), 64, 0, 0, 0, ...ascii("WEBP"), ...ascii(chunk), 32, 0, 0, 0, ...body, ...new Array(16).fill(0)]);

  it("reads a poster's pixel size from its first bytes", () => {
    expect(imageSize(sizedJPEG(1600, 900), "image/jpeg")).toEqual({ width: 1600, height: 900 });
    expect(imageSize(sizedPNG(1200, 630), "image/png")).toEqual({ width: 1200, height: 630 });
    expect(imageSize(sizedPNG(70000, 3), "image/png")).toEqual({ width: 70000, height: 3 });
    // Lossy, lossless and extended WebP.
    expect(imageSize(webp("VP8 ", [0, 0, 0, 0x9d, 0x01, 0x2a, 0x40, 0x06, 0x84, 0x03]), "image/webp")).toEqual({ width: 1600, height: 900 });
    const bits = (1599) | (899 << 14);
    expect(imageSize(webp("VP8L", [0x2f, bits & 0xff, (bits >> 8) & 0xff, (bits >> 16) & 0xff, (bits >>> 24) & 0xff]), "image/webp")).toEqual({ width: 1600, height: 900 });
    expect(imageSize(webp("VP8X", [0, 0, 0, 0, 0x3f, 0x06, 0, 0x83, 0x03, 0]), "image/webp")).toEqual({ width: 1600, height: 900 });
  });

  it("gives up on what it can't read, rather than guess", () => {
    expect(imageSize(jpeg(64), "image/jpeg")).toBe(null);
    expect(imageSize(sizedJPEG(1600, 900).slice(0, 30), "image/jpeg")).toBe(null);
    expect(imageSize(sizedPNG(0, 900), "image/png")).toBe(null);
    expect(imageSize(sizedPNG(1600, 900), "image/jpeg")).toBe(null);
    expect(imageSize(mp4(64), "video/mp4")).toBe(null);
  });

  it("has a preview size limit, from the vars", () => {
    expect(limits({}).previewBytes).toBe(5 * MB);
    expect(limits({ MAX_PREVIEW_MB: "1" }).previewBytes).toBe(MB);
  });
});

describe("IDs and tokens", () => {
  it("makes 12-character base62 IDs that don't repeat", () => {
    const ids = new Set(Array.from({ length: 5000 }, newID));
    expect(ids.size).toBe(5000);
    for (const id of ids) expect(id).toMatch(ID_PATTERN);
  });

  it("uses every base62 character", () => {
    const seen = new Set(Array.from({ length: 2000 }, newID).join(""));
    expect(seen.size).toBe(62);
  });

  it("makes 256-bit URL-safe tokens", () => {
    const token = newToken();
    expect(token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(newToken()).not.toBe(token);
  });
});

describe("byte ranges", () => {
  it("reads the ranges video players ask for", () => {
    expect(parseRange(null, 100)).toBe(null);
    expect(parseRange("bytes=0-1", 100)).toEqual({ start: 0, end: 1 });
    expect(parseRange("bytes=0-", 100)).toEqual({ start: 0, end: 99 });
    expect(parseRange("bytes=90-200", 100)).toEqual({ start: 90, end: 99 });
    expect(parseRange("bytes=-10", 100)).toEqual({ start: 90, end: 99 });
    expect(parseRange("bytes=-500", 100)).toEqual({ start: 0, end: 99 });
  });

  it("sends the whole file for ranges it doesn't serve, and refuses ones past the end", () => {
    expect(parseRange("bytes=0-1,5-9", 100)).toBe(null);
    expect(parseRange("bytes=9-3", 100)).toBe(null);
    expect(parseRange("items=0-1", 100)).toBe(null);
    expect(parseRange("bytes=100-", 100)).toBe("unsatisfiable");
    expect(parseRange("bytes=-0", 100)).toBe("unsatisfiable");
  });
});

describe("viewer languages", () => {
  it("follows Accept-Language", () => {
    expect(strings("ja-JP,ja;q=0.9,en;q=0.8").lang).toBe("ja");
    expect(strings("zh-TW,zh;q=0.9").lang).toBe("zh-Hant");
    expect(strings("zh-Hant-HK").lang).toBe("zh-Hant");
    expect(strings("zh-CN").lang).toBe("zh-Hans");
    expect(strings("fr-FR,de;q=0.5").lang).toBe("fr");
    expect(strings("de-AT").lang).toBe("de");
    expect(strings("pt-PT").lang).toBe("pt-BR");
    expect(strings("it-IT,ko;q=0.5").lang).toBe("ko");
    expect(strings("es-419").lang).toBe("es");
    expect(strings("ru").lang).toBe("ru");
    expect(strings("en;q=0.2,ja;q=0.9").lang).toBe("ja");
    expect(strings("it-IT,nl;q=0.5").lang).toBe("en");
    expect(strings("constructor").lang).toBe("en");
    expect(strings(null).lang).toBe("en");
  });

  it("has every text in every language", () => {
    const en = strings("en");
    for (const tag of ["zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "de", "pt-BR", "ru"]) {
      const t = strings(tag);
      expect(t.lang).toBe(tag);
      expect(Object.keys(t).sort()).toEqual(Object.keys(en).sort());
      expect(Object.keys(t.reasons)).toEqual(Object.keys(en.reasons));
      expect(t.site).toBe(tag.toLowerCase() + "/");
    }
    expect(en.site).toBe("");
  });

  it("says when a link expires", () => {
    const t = strings("en");
    expect(t.expires(30 * 86400000)).toBe("Expires in 30 days");
    expect(t.expires(86400000)).toBe("Expires in 24 hours");
    expect(t.expires(3600000)).toBe("Expires in 1 hour");
    expect(t.expires(60000)).toBe("Expires in less than an hour");
  });

  it("counts in Russian", () => {
    const t = strings("ru");
    expect(t.expires(21 * 3600000)).toBe("Истекает через 21 час");
    expect(t.expires(2 * 3600000)).toBe("Истекает через 2 часа");
    expect(t.expires(11 * 3600000)).toBe("Истекает через 11 часов");
    expect(t.expires(2 * 86400000)).toBe("Истекает через 2 дня");
    expect(t.expires(21 * 86400000)).toBe("Истекает через 21 день");
    expect(t.expires(30 * 86400000)).toBe("Истекает через 30 дней");
  });
});
