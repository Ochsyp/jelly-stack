// Plans the picture: copied or encoded, why, with which filters and how many bits.
const { ending, isPicture, rateOf } = require('./film');

const TONE_MAP = 'tonemapx=tonemap=bt2390:t=bt709:m=bt709:p=bt709:r=tv:format=yuv420p';
// tonemapx has a curve of its own for HLG that makes bright areas too bright. As PQ it comes out like HDR10.
const HLG_TO_PQ = 'zscale=tin=arib-std-b67:min=2020_ncl:pin=2020:rin=tv:t=smpte2084:m=2020_ncl:p=2020:r=tv:npl=1000,format=yuv420p10le';
const WIDE_TO_NORMAL = 'zscale=tin=2020_10:min=2020_ncl:pin=2020:rin=tv:t=709:m=709:p=709:r=tv';
const LIMITS = { '480p': [854, 480], '576p': [1024, 576], '720p': [1280, 720], '1080p': [1920, 1080], '1440p': [2560, 1440], '4k': [3840, 2160] };
const MORE = 8; // some 1080p films are 1088 high

// The class of a size. An odd size counts as the next larger class, so every film has one.
const classOf = (w, h) => {
  const [long, short] = [Math.max(w, h), Math.min(w, h)];
  if (long <= 854 && short <= 480 + MORE) return '480p';
  if (long <= 4096 && short <= 2160 + MORE && (long > 3840 || short > 1440 + MORE)) return '4k';
  return Object.keys(LIMITS).find((c) => long <= LIMITS[c][0] && short <= LIMITS[c][1] + MORE) || '8k';
};

const look = (v) => {
  const side = v.side_data_list || [];
  const dolby = side.find((d) => d.dv_profile !== undefined);
  const hlg = v.color_transfer === 'arib-std-b67';
  const onlyDolby = Boolean(dolby && Number(dolby.dv_bl_signal_compatibility_id || 0) === 0);
  const turned = side.some((d) => Math.abs(Number(d.rotation)) % 180 === 90);
  const [n, d] = String(v.avg_frame_rate || v.r_frame_rate || '25/1').split('/').map(Number);
  return {
    hlg, onlyDolby, dolby: Boolean(dolby), hdr: hlg || v.color_transfer === 'smpte2084' || onlyDolby,
    wide: v.color_primaries === 'bt2020', full: v.color_range === 'pc', ten: /p1[0-6]|10le|12le/.test(String(v.pix_fmt)),
    width: turned ? v.height : v.width, height: turned ? v.width : v.height, fps: n > 0 && d > 0 && n / d < 500 ? n / d : 25,
  };
};

const matches = (list, file, streams) => list.filter((x) => x === ending(file) || x === (streams.find(isPicture) || {}).codec_name);

const planPicture = (v, file, measured, set, say, report) => {
  const f = look(v);
  const h264 = set.codec === 'h264';
  const interlaced = ['tt', 'bb', 'tb', 'bt'].includes(measured.field || v.field_order);
  const own = classOf(f.width, f.height);
  const [L, S] = LIMITS[set.max_size] || [Infinity, Infinity];
  const huge = own === '8k';
  const tooLarge = !(huge && set.above_4k === 'keep the size')
    && (Math.max(f.width, f.height) > L + (L === 3840 ? 256 : 0) || Math.min(f.width, f.height) > S + MORE);
  const by = tooLarge ? Math.min(L / Math.max(f.width, f.height), S / Math.min(f.width, f.height)) : 1;
  const even = (x) => 2 * Math.floor((x * by) / 2 + 0.01);
  const [width, height] = [even(f.width), even(f.height)];
  const size = classOf(width, height);
  // Dolby Vision of the kind that has no normal HDR inside cannot be kept, its colours would be wrong.
  const keepHdr = f.hdr && set.hdr === 'keep HDR' && !f.onlyDolby;
  if (f.hdr && set.hdr === 'keep HDR' && f.onlyDolby) report('this kind of Dolby Vision cannot be kept, the film gets normal colours');
  const rate = measured.rate || 0; // kbit/s
  const most = set[`max_rate_${size === '4k' && keepHdr ? '4k_hdr' : size}`];
  const fixed = set.aim === 'fixed data rate' && !(huge && set.above_4k === 'keep the size') ? set[`rate_${size === '4k' && keepHdr ? '4k_hdr' : size}`] : null;
  const above = rate > 0 && fixed !== null && rate > (fixed * set.rate_limit) / 100;

  const reasons = [];
  const why = (is, text) => { if (is) reasons.push(text); };
  why(v.codec_name !== set.codec, 'format');
  why(h264 ? v.pix_fmt !== 'yuv420p' : !['yuv420p', 'yuv420p10le'].includes(v.pix_fmt), 'colour depth');
  why(v.codec_name === 'h264' && h264 && !/^(constrained )?baseline$|^main$|^high$/i.test(String(v.profile)), 'profile');
  why(v.codec_name === 'h264' && h264 && Math.max(width, height) <= 1920 && Number(v.level) > 42, 'level');
  why(tooLarge, 'size');
  why(f.hdr && !keepHdr, 'HDR');
  why(!f.hdr && f.wide && set.hdr !== 'keep HDR', 'wide colours');
  why(f.full && !f.hdr, 'full range');
  why(interlaced && set.deinterlace !== 'off', 'interlaced');
  if (v.codec_name === set.codec) {
    why(set.max_key_gap !== null && measured.gap > set.max_key_gap, 'key frames');
    why(fixed === null ? most !== null && rate > most : above, 'data rate');
  }
  if (set.picture === 'always' && !reasons.length) reasons.push('set to always');

  const skipped = matches(set.skip_picture, file, [v]);
  const alone = [set.picture === 'never' && 'set to never', skipped.length && `skip_picture has ${skipped[0]}`,
    f.hdr && set.hdr === 'leave the picture alone' && 'it is HDR', reasons.length && fixed !== null && rate > 0 && !above
      && set.below_rate === 'leave the picture alone' && 'it is below the fixed data rate'].filter(Boolean);
  const encode = reasons.length > 0 && !alone.length;
  say(encode ? `The picture is encoded, because of: ${reasons.join(', ')}` : `The picture is copied: ${alone[0] || 'it is fine'}`);
  if (encode && f.dolby && keepHdr) report('the extra layer of Dolby Vision cannot survive a new encode, normal HDR stays');

  const ten = keepHdr || (!h264 && f.ten && !f.hdr);
  const filters = [];
  if (interlaced && set.deinterlace !== 'off') {
    // When ffprobe does not name the field order, the frames do not either.
    const parity = !['tt', 'bb', 'tb', 'bt'].includes(v.field_order) ? `:parity=${['bb', 'bt'].includes(measured.field) ? 'bff' : 'tff'}` : '';
    filters.push(`bwdif=mode=${set.deinterlace === 'smooth' ? 'send_field' : 'send_frame'}${parity}`);
  }
  // Before the colours, because they are much faster on a small picture.
  if (tooLarge) filters.push(`scale=${width}:${height}`);
  else if (width !== f.width || height !== f.height) filters.push(`crop=${width}:${height}:0:0`);
  if (f.hdr && !keepHdr) filters.push(...(f.hlg ? [HLG_TO_PQ, `${TONE_MAP}:apply_dovi=0`] : [TONE_MAP]));
  if (!f.hdr && f.wide && set.hdr !== 'keep HDR') filters.push(WIDE_TO_NORMAL);
  if (f.full && !f.hdr) filters.push('scale=out_range=tv');
  if (set.extra_filter) filters.push(set.extra_filter);

  // Encoding a film again that has the wanted format cannot make it better, so it stays near its own rate.
  const near = v.codec_name === set.codec && rate > 0 && set.own_rate_factor !== null ? Math.round(rate * set.own_rate_factor) : 0;
  let mode;
  if (fixed !== null && above) mode = { kind: 'rate', rate: fixed, peak: Math.round(fixed * set.peak_factor), buffer: Math.round(fixed * set.buffer_factor) };
  else if (near && (most === null || near < most)) mode = { kind: 'rate', rate: near, peak: most || near * 4, buffer: 2 * (most || near * 4) };
  else mode = { kind: 'quality', most };
  return {
    index: v.index, encode, reasons, filters, ten, keepHdr, hdr: f.hdr, width, height, size, mode, codec: encode ? set.codec : v.codec_name,
    // These may not stay as they are: not every player shows them, or not in the right colours.
    must: encode && reasons.some((r) => ['format', 'colour depth', 'profile', 'HDR', 'wide colours'].includes(r)),
    fps: f.fps * (interlaced && set.deinterlace === 'smooth' ? 2 : 1), interlaced: interlaced && !(encode && set.deinterlace !== 'off'),
    // An encoder sets its key frames in time, but a hole in the recording makes a gap longer.
    maxGap: encode ? Math.max(4 * set.key_frame_every, 8) : null, smallerThan: encode && reasons.join() === 'data rate' ? measured.bytes : 0,
    colours: { color_primaries: v.color_primaries, color_transfer: v.color_transfer, color_space: v.color_space },
  };
};

// The highest data rate that keeps the whole file inside the limit, for a second try. 0 when that is less than the old
// picture has: then a new one would only be worse. The buffer may hold two seconds more than the average.
const rateThatFits = (j, set) => {
  const { film, plan: { picture, sound }, measured } = j;
  const limit = Math.min(...[set.live_size_limit, set.max_file_size].filter((x) => x !== null));
  const all = (film.size * 8 * limit) / 100 / film.length / 1000;
  const heard = sound.reduce((sum, s) => sum + (s.copy ? rateOf(film.streams.find((x) => x.index === s.index)) / 1000 : s.rate), 0);
  const most = (all * 0.95 - heard) * (film.length / (film.length + 2));
  const peak = Math.floor(Math.min(most, picture.mode.most || picture.mode.peak || Infinity));
  const rate = Math.floor(peak * 0.85);
  return rate > measured.picture.rate ? { kind: 'rate', rate, peak, buffer: 2 * peak } : null;
};

module.exports = { rateThatFits, planPicture, classOf, look, matches };
