// One table for all makers and formats: how each encoder is told its quality, its limits and its key frames.
const fs = require('fs');
const { run } = require('./film');
const { TUNING } = require('./settings');

const NAMES = { nvidia: 'nvenc', intel: 'qsv', amd: 'amf', vaapi: 'vaapi', apple: 'videotoolbox', rockchip: 'rkmpp' };
const CARDS = Object.keys(NAMES); // in the order "auto" tries them
const SOFTWARE = { h264: 'libx264', hevc: 'libx265', av1: 'libsvtav1' };
const encoderName = (maker, format) => (maker === 'processor' ? SOFTWARE[format] : `${format}_${NAMES[maker]}`);
const words = (text) => (String(text).match(/"[^"]*"|'[^']*'|\S+/g) || []).map((w) => w.replace(/^(["'])(.*)\1$/, '$2'));

// mode: { kind: 'quality', most } or { kind: 'rate', rate, peak, buffer }, all in kbit/s. most is null without a limit.
const RATE = {
  nvidia: (m, q) => (m.kind === 'rate' ? ['-rc', 'vbr', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : ['-rc', 'vbr', '-cq', q, '-b:v', '0', ...(m.most ? ['-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`] : [])]),
  processor: (m, q, format) => (m.kind === 'rate' ? ['-b:v', `${m.rate}k`, ...(format === 'av1' ? [] : ['-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`])]
    : ['-crf', q, ...(m.most ? ['-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`] : [])]),
  // A quality with a limit is Intel's mode QVBR, and that needs an average below the limit. Its look-ahead mode ignores the limit.
  intel: (m, q) => (m.kind === 'rate' ? ['-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : ['-global_quality', q, ...(m.most ? ['-b:v', `${Math.round(m.most * 0.9)}k`, '-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`] : [])]),
  amd: (m, q) => (m.kind === 'rate' ? ['-rc', 'vbr_peak', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : m.most ? ['-rc', 'qvbr', '-qvbr_quality_level', q, '-b:v', `${Math.round(m.most * 0.9)}k`, '-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`]
      : ['-rc', 'cqp', '-qp_i', q, '-qp_p', q]),
  vaapi: (m, q) => (m.kind === 'rate' ? ['-rc_mode', 'VBR', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : m.most ? ['-rc_mode', 'QVBR', '-global_quality', q, '-b:v', `${Math.round(m.most * 0.9)}k`, '-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`]
      : ['-rc_mode', 'CQP', '-global_quality', q]),
  // Only Apple's own chips know a quality. On the others the trial fails and a data rate is taken.
  apple: (m, q) => (m.kind === 'rate' ? ['-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`] : ['-q:v', q, ...(m.most ? ['-maxrate', `${m.most}k`] : [])]),
  rockchip: (m, q) => (m.kind === 'rate' ? ['-rc_mode', 'VBR', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`]
    : ['-rc_mode', 'CQP', '-qp_init', q, '-qp_max', String(Math.min(51, Number(q) + 8)), '-qp_min', String(Math.max(0, Number(q) - 8))]),
};
const SPEED = { nvidia: '-preset', processor: '-preset', intel: '-preset', amd: '-quality', vaapi: '-compression_level' };
const KEY = { nvidia: ['-forced-idr', '1'], intel: ['-forced_idr', '1'], amd: ['-forced_idr', '1'], vaapi: ['-idr_interval', '0'] };
const PROFILE = { h264: () => 'high', hevc: (ten) => (ten ? 'main10' : 'main') };

const pixels = (maker, ten) => (['nvidia', 'processor'].includes(maker) ? (ten ? (maker === 'nvidia' ? 'p010le' : 'yuv420p10le') : 'yuv420p') : ten ? 'p010le' : 'nv12');

// The filters end with the pixels the encoder wants. VAAPI wants the picture on the card.
const lastFilters = (maker, ten) => [`format=${pixels(maker, ten)}`, ...(maker === 'vaapi' ? ['hwupload'] : [])];

// Everything behind "-c:v". plan is what "Plan the picture" wrote, choice what "Choose the encoder" found.
const encoderArgs = (choice, plan, set) => {
  const { maker } = choice;
  const format = plan.codec;
  const at = `${maker}_${format}`;
  let extra = words(set[`extra_${at}`]);
  const speed = set[`speed_${at}`];
  if (choice.withoutB) extra = extra.filter((x, i) => x !== '-bf' && extra[i - 1] !== '-bf');
  let { mode } = plan;
  if (choice.onlyRate && mode.kind === 'quality') mode = { kind: 'rate', rate: Math.round((mode.most || 8000) / 2), peak: mode.most || 8000, buffer: 2 * (mode.most || 8000) };
  const rate = RATE[maker](choice.noLimit ? { ...mode, most: null } : mode, String(set[`quality_${at}`]), format);
  const profile = PROFILE[format] && !(maker === 'rockchip' && plan.ten) ? ['-profile:v', PROFILE[format](plan.ten)] : [];
  return [encoderName(maker, format), ...(speed && SPEED[maker] ? [SPEED[maker], speed] : []), ...rate, ...extra, ...profile, ...(KEY[maker] || []),
    '-g', String(Math.max(1, Math.round(plan.fps * set.key_frame_every))), '-force_key_frames', `expr:gte(t,n_forced*${set.key_frame_every})`,
    ...(plan.keepHdr ? ['-color_primaries', plan.colours.color_primaries || 'bt2020', '-color_trc', plan.colours.color_transfer || 'smpte2084', '-colorspace', plan.colours.color_space || 'bt2020nc'] : [])];
};

const DEVICES = () => { try { return fs.readdirSync('/dev/dri').filter((d) => d.startsWith('renderD')).map((d) => `/dev/dri/${d}`); } catch (e) { return []; } };

// One second of a moving picture in the size of the result, with everything the real encode will use.
const trySecond = async (args, choice, plan, set) => {
  const list = [...(choice.device ? ['-vaapi_device', choice.device] : []), '-f', 'lavfi', '-i', `testsrc2=s=${plan.width}x${plan.height}:r=25:d=1`,
    '-vf', lastFilters(choice.maker, plan.ten).join(','), '-c:v', ...encoderArgs(choice, plan, set), '-f', 'null', '-'];
  return run(args, 0, list, { quiet: true, limit: 60 }).then(() => '', (e) => e.message.split(' | ')[0].slice(0, 200));
};

// The ways to try one maker: as set, then without what older cards do not know.
const ways = (maker, plan) => {
  const devices = maker === 'vaapi' ? DEVICES() : [undefined];
  const more = { nvidia: [{ withoutB: true }], amd: [{ withoutB: true }], vaapi: [{ noLimit: true }], apple: [{ onlyRate: true }] }[maker] || [];
  return devices.flatMap((device) => [{}, ...(plan.mode.kind === 'rate' ? more.filter((m) => m.withoutB) : more)].map((m) => ({ maker, ...(device ? { device } : {}), ...m })));
};

// The maker works with the values it came with, but not with yours: then a value is wrong, and nothing else should be tried.
const blameValues = async (args, choice, plan, set) => {
  const at = `${choice.maker}_${plan.codec}`;
  const [quality, speed, extra] = TUNING[choice.maker][plan.codec];
  const names = Object.entries({ quality, speed, extra }).filter(([k, v]) => String(set[`${k}_${at}`]) !== v);
  if (!names.length) return;
  const error = await trySecond(args, choice, plan, set);
  if (!error || await trySecond(args, choice, plan, { ...set, [`quality_${at}`]: quality, [`speed_${at}`]: speed, [`extra_${at}`]: extra })) return;
  throw new Error(`${choice.maker} works here, but not with ${names.map(([k]) => `"${k}_${at}" = "${set[`${k}_${at}`]}"`).join(', ')}: ${error}`);
};

const pick = async (args, plan, set, { onlyProcessor }, say, report) => {
  const processor = { maker: 'processor' };
  const gpuWorker = String(args.workerType).includes('gpu');
  if (onlyProcessor || set.encoder === 'processor') { say('Encoder: processor'); return processor; }
  if (!gpuWorker) {
    say(`Encoder: processor, because this is a CPU worker${set.encoder === 'auto' ? '' : `. "${set.encoder}" needs a GPU worker`}`);
    if (set.encoder !== 'auto' && set.encoder_fallback === 'error') throw new Error(`Setting "encoder" is "${set.encoder}", but this is a CPU worker`);
    return processor;
  }
  for (const maker of set.encoder === 'auto' ? CARDS : [set.encoder]) {
    if (!TUNING[maker][plan.codec]) { say(`${maker}: has no ${plan.codec}`); continue; }
    const list = ways(maker, plan);
    if (!list.length) say(`${maker}: no card found`);
    for (const choice of list) {
      const error = await trySecond(args, choice, plan, set);
      if (!error) {
        say(`Encoder: ${maker}${choice.withoutB ? ', without B-frames' : ''}`);
        if (choice.noLimit) report('this card has no quality with a highest rate, so the limit does not hold');
        if (choice.onlyRate) report('this Mac has no quality setting, so a data rate is used');
        return choice;
      }
      say(`${maker} does not work here: ${error}`);
    }
    if (list.length) await blameValues(args, list[0], plan, set);
  }
  if (set.encoder !== 'auto') {
    if (set.encoder_fallback === 'error') throw new Error(`Setting "encoder" is "${set.encoder}", but it does not work here`);
    report(`the encoder ${set.encoder} does not work here, the processor was used`);
  }
  say('Encoder: processor');
  return processor;
};

const chooseEncoder = async (args, plan, set, limits, say, report) => {
  const choice = await pick(args, plan, set, limits, say, report);
  if (choice.maker === 'processor') await blameValues(args, choice, plan, set);
  return choice;
};

const HWACCEL = { nvidia: 'cuda', intel: 'qsv', amd: 'vaapi', vaapi: 'vaapi', apple: 'videotoolbox', rockchip: 'rkmpp', processor: 'auto' };

module.exports = { chooseEncoder, encoderArgs, encoderName, lastFilters, words, trySecond, HWACCEL, CARDS };
