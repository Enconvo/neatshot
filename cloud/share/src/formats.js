// What a share may hold, and the limits on it. Every limit can be changed with a [vars] entry in wrangler.toml.

export const MB = 1024 * 1024;
export const HOUR = 3600 * 1000;
export const DAY = 24 * HOUR;

/** The allowlist: each type a share's file may have, with the extension and kind it is served as. */
export const FORMATS = Object.freeze(Object.assign(Object.create(null), {
  "image/png": { ext: "png", kind: "image" },
  "image/jpeg": { ext: "jpg", kind: "image" },
  "image/webp": { ext: "webp", kind: "image" },
  "image/gif": { ext: "gif", kind: "animation" },
  "video/mp4": { ext: "mp4", kind: "video" },
  "video/quicktime": { ext: "mov", kind: "video" },
}));

export const formatOf = (type) => (typeof type === "string" && Object.hasOwn(FORMATS, type) ? FORMATS[type] : null);

/** A poster is the small still that link previews in chats show; for a video, also the frame before it plays. */
export const POSTER_TYPES = ["image/jpeg", "image/png", "image/webp"];

/** How long a link stays up, in seconds: always 1 day. A longer time asked for (an older app offered 7 and 30 days) is cut
 *  to this, and links are deleted once it has passed. */
export const MAX_EXPIRY = 86400;
export const EXPIRY_OPTIONS = [MAX_EXPIRY];
export const DEFAULT_EXPIRY = MAX_EXPIRY;

/** How long an ended link's page still says why it ended (expired, deleted…), from a hash of its ID. */
export const ENDED_MEMORY = 30 * DAY;

function number(value, fallback) {
  const parsed = Number(value);
  return value !== undefined && value !== "" && Number.isFinite(parsed) && parsed >= 0 ? parsed : fallback;
}

export function limits(env) {
  return {
    imageBytes: number(env.MAX_IMAGE_MB, 25) * MB,
    animationBytes: number(env.MAX_GIF_MB, 50) * MB,
    videoBytes: number(env.MAX_VIDEO_MB, 500) * MB,
    posterBytes: number(env.MAX_POSTER_MB, 2) * MB,
    // The biggest file a link preview may fetch as its image: X takes up to 5 MB, and other chat apps give up sooner.
    // A bigger image is previewed by its poster, or not at all.
    previewBytes: number(env.MAX_PREVIEW_MB, 5) * MB,
    // A link can be handed out before its file has arrived. If the file hasn't arrived this long after the share was
    // made, the upload is refused and the link says it didn't finish.
    uploadWindow: Math.max(1, number(env.UPLOAD_WINDOW_HOURS, 2)) * HOUR,
    // A Worker request body is limited to 100 MB on the zone's plan: bigger files are sent in parts.
    singleBytes: number(env.SINGLE_UPLOAD_MB, 32) * MB,
    partBytes: Math.max(5 * MB, number(env.PART_MB, 16) * MB),
    install: {
      hour: number(env.INSTALL_UPLOADS_PER_HOUR, 30),
      day: number(env.INSTALL_UPLOADS_PER_DAY, 200),
      dayBytes: number(env.INSTALL_MB_PER_DAY, 2048) * MB,
    },
    address: {
      hour: number(env.ADDRESS_UPLOADS_PER_HOUR, 60),
      day: number(env.ADDRESS_UPLOADS_PER_DAY, 400),
      dayBytes: number(env.ADDRESS_MB_PER_DAY, 4096) * MB,
    },
    // All uploads together, so a free service can't run up an unbounded bill. 0 turns the cap off.
    globalDayBytes: number(env.GLOBAL_GB_PER_DAY, 50) * 1024 * MB,
    reportsPerHour: number(env.ADDRESS_REPORTS_PER_HOUR, 10),
    // Reports from this many different networks hide a link until it is reviewed. 0 never hides one.
    hideAfterReports: number(env.HIDE_AFTER_REPORTS, 3),
  };
}

export function maxBytes(type, limit) {
  switch (formatOf(type)?.kind) {
    case "image": return limit.imageBytes;
    case "animation": return limit.animationBytes;
    case "video": return limit.videoBytes;
    default: return 0;
  }
}

// ISO base media brands that are still images, not video.
const IMAGE_BRANDS = new Set(["heic", "heix", "heim", "heis", "mif1", "msf1", "avif", "avis"]);
const QUICKTIME_ATOMS = ["ftyp", "moov", "wide", "free", "mdat", "skip", "pnot"];

/** Whether a file's first bytes are what its declared type says, so a link only ever serves an allowed format. */
export function matchesType(head, type) {
  const ascii = (offset, text) => head.length >= offset + text.length && [...text].every((c, i) => head[offset + i] === c.charCodeAt(0));
  const brand = String.fromCharCode(...head.slice(8, 12));
  switch (type) {
    case "image/png": return [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a].every((value, i) => head[i] === value);
    case "image/jpeg": return head.length >= 3 && head[0] === 0xff && head[1] === 0xd8 && head[2] === 0xff;
    case "image/gif": return ascii(0, "GIF87a") || ascii(0, "GIF89a");
    case "image/webp": return ascii(0, "RIFF") && ascii(8, "WEBP");
    case "video/mp4": return ascii(4, "ftyp") && !IMAGE_BRANDS.has(brand);
    case "video/quicktime": return QUICKTIME_ATOMS.some((atom) => ascii(4, atom)) && !(ascii(4, "ftyp") && IMAGE_BRANDS.has(brand));
    default: return false;
  }
}

/** The pixel size a PNG, JPEG or WebP image's first bytes give, or null: a poster's, for link previews. */
export function imageSize(head, type) {
  const u16 = (i) => (head[i] << 8) | head[i + 1], le16 = (i) => head[i] | (head[i + 1] << 8), le24 = (i) => le16(i) | (head[i + 2] << 16);
  const ascii = (offset, text) => head.length >= offset + text.length && [...text].every((c, i) => head[offset + i] === c.charCodeAt(0));
  const size = (width, height) => (width > 0 && height > 0 ? { width, height } : null);
  if (!matchesType(head, type)) return null;
  switch (type) {
    case "image/png":
      return ascii(12, "IHDR") && head.length >= 24 ? size(u16(16) * 65536 + u16(18), u16(20) * 65536 + u16(22)) : null;
    case "image/jpeg":
      // The frame header (SOF0–SOF15, but not DHT, JPG or DAC) follows any metadata segments.
      for (let i = 2; i + 9 <= head.length;) {
        if (head[i] !== 0xff) return null;
        const marker = head[i + 1];
        if (marker === 0xff) { i += 1; continue; }
        if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) return size(u16(i + 7), u16(i + 5));
        if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) { i += 2; continue; }
        if (marker === 0xd9 || marker === 0xda) return null;
        i += 2 + u16(i + 2);
      }
      return null;
    case "image/webp":
      if (ascii(12, "VP8X") && head.length >= 30) return size(1 + le24(24), 1 + le24(27));
      if (ascii(12, "VP8L") && head.length >= 25 && head[20] === 0x2f) {
        const bits = head[21] | (head[22] << 8) | (head[23] << 16) | (head[24] << 24);
        return size(1 + (bits & 0x3fff), 1 + ((bits >>> 14) & 0x3fff));
      }
      if (ascii(12, "VP8 ") && head.length >= 30) return size(le16(26) & 0x3fff, le16(28) & 0x3fff);
      return null;
    default: return null;
  }
}
