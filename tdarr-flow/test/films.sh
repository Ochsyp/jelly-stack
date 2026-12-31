#!/usr/bin/env bash
# Makes the made-up films of the tests:  TDARR_NODE=folder bash films.sh FOLDER
# shellcheck disable=SC2046,SC2086 # the helpers print several words, and ffmpeg needs each one alone
set -e
: "${TDARR_NODE:?the folder of an installed Tdarr node}"; mkdir -p "${1:?folder}"; cd "$1"; F=$TDARR_NODE/assets/app/ffmpeg/linux_x64/ffmpeg
f(){ $F -v error -y "$@"; }
V8="-c:v libx264 -preset veryfast -crf 28 -pix_fmt yuv420p -profile:v high"
vid(){ echo "-f lavfi -i testsrc2=s=${1:-1280x720}:r=25:d=${2:-20}"; }
snd(){ echo "-f lavfi -i anoisesrc=c=pink:r=48000:a=${1:-0.3}:d=${2:-20}:seed=${3:-1},volume='0.55+0.45*sin(2*PI*t/5)':eval=frame,aformat=channel_layouts=mono"; }
E="-metadata:s:a:0 language=eng"
python3 - <<'P'
import struct
o=b''
for i in range(3):
    t=90000*(2+i*3)
    pcs=struct.pack('>HHBHBBBB',1280,720,0x10,i,0x80,0,0,0)
    for typ,b in((0x16,pcs),(0x80,b'')): o+=b'PG'+struct.pack('>IIBH',t,0,typ,len(b))+b
open('p.sup','wb').write(o)
P
printf '1\n00:00:02,000 --> 00:00:04,000\nHello there\n\n2\n00:00:06,000 --> 00:00:08,000\nSecond line\n' > a.srt
cat > a.ass <<'A'
[Script Info]
ScriptType: v4.00+
PlayResX: 1280
PlayResY: 720

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,40,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\i1}Spoken line
Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,{\p1}m 0 0 l 100 0 100 100{\p0}
Dialogue: 0,0:00:07.00,0:00:08.00,Default,,0,0,0,,{\pos(100,100)}SIGN TEXT
A
printf ';FFMETADATA1\ntitle=T\n[CHAPTER]\nTIMEBASE=1/1\nSTART=0\nEND=10\ntitle=One\n[CHAPTER]\nTIMEBASE=1/1\nSTART=10\nEND=20\ntitle=Two\n' > ch.txt
(f $(vid) $(snd 0.3) $(snd 0.2 20 2) -i a.srt -i a.ass -i ch.txt -map 0 -map 1 -map 2 -map 3 -map 4 -map_chapters 5 -c:v libx265 -preset ultrafast -x265-params log-level=none -c:a ac3 -ac:a:0 6 -c:s:0 srt -c:s:1 ass \
  -metadata:s:a:0 language=ger -metadata:s:a:1 language=eng -metadata:s:s:0 language=eng -disposition:s:0 forced -metadata:s:s:1 language=ger "It's a \"test\" [x], 100% & more.mkv") &
(f $(vid) $(snd) $(snd 0.3 20 2) $(snd 0.3 20 3) $(snd 0.3 20 4) -map 0 -map 1 -map 2 -map 3 -map 4 $V8 -c:a ac3 -ac:a:0 6 -ac:a:1 2 -ac:a:2 6 -ac:a:3 2 -metadata:s:a:0 language=eng -metadata:s:a:0 title=Commentary -metadata:s:a:1 language=eng -metadata:s:a:2 language=fre -metadata:s:a:3 language=eng twolang.mkv) &
(f $(vid) $(snd) -i p.sup -map 0 -map 1 -map 2 $V8 -c:a aac -c:s copy -metadata:s:a:0 language=jpn -metadata:s:s:0 language=eng pgs.mkv) &
(f $(vid) $(snd) $V8 -c:a flac -ac 8 -metadata:s:a:0 language=eng s71.mkv) &
(f $(vid) $(snd) -map 0 -map 1 $V8 -g 100 -af loudnorm=I=-16:TP=-3:LRA=7,aresample=48000 -c:a aac -b:a 160k -ac 2 -metadata:s:a:0 language=eng fits.mp4) &
(f $(vid 1280x720 30) $(snd 0.3 30) $V8 -g 900 -sc_threshold 0 -c:a aac -ac 2 gaps.mkv) &
(f $(vid) -f lavfi -i anullsrc=r=48000:cl=stereo:d=20 $V8 -c:a aac -metadata:s:a:0 language=eng silent.mkv) &
(f $(vid) $V8 -an nosound.mkv) &
(f $(vid) $(snd 0.003) $V8 -c:a flac -ac 2 -metadata:s:a:0 language=ger quiet.mkv) &
(f $(vid 1920x1080 20) $(snd) -vf noise=alls=40:allf=t -c:v libx264 -preset veryfast -b:v 20M -maxrate 22M -bufsize 30M -pix_fmt yuv420p -c:a aac -ac 2 -metadata:s:a:0 language=eng big.mkv) &
(f $(vid 720x576 20) $(snd) -vf "tinterlace=interleave_top,setfield=tff" -c:v mpeg2video -b:v 5M -flags +ildct+ilme -aspect 16:9 -c:a mp2 -ac 2 -metadata:s:a:0 language=ger old.mkv) &
(f $(vid) $(snd) $V8 -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc -c:a aac -ac 2 pq8.mkv) &
(f $(vid) $(snd) -c:v libx265 -preset ultrafast -x265-params log-level=none -pix_fmt yuv420p10le -color_primaries bt2020 -color_trc bt2020-10 -colorspace bt2020nc -c:a aac -ac 2 wide.mkv) &
(f $(vid 3840x1600 8) $(snd 0.3 8) $V8 -preset ultrafast -c:a eac3 -ac 6 -metadata:s:a:0 language=eng uhd.mkv) &
(f $(vid 720x480 20) $(snd) -c:v mpeg4 -vtag XVID -bf 2 -b:v 1500k -c:a libmp3lame -ac 2 veryold.avi) &
(f $(vid 1280x720 20) $(snd) -vf "select='not(mod(n,2))+gt(n,250)'" -fps_mode vfr $V8 -g 100 -c:a libopus -b:a 128k -ac 2 -metadata:s:a:0 language=eng vfr.mkv) &
wait

for k in "hdr10 smpte2084" "hlg arib-std-b67"; do set -- $k
 (f -f lavfi -i testsrc2=s=1920x1080:r=25:d=10 -f lavfi -i anoisesrc=c=pink:r=48000:a=0.3:d=10 -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=$2:colorspace=bt2020nc:range=tv" -c:v libx265 -preset ultrafast -x265-params log-level=none -c:a ac3 -ac 6 -metadata:s:a:0 language=eng $1.mkv) & done
f $(vid) $(snd) $V8 -g 100 -af loudnorm=I=-16:TP=-3:LRA=7,aresample=48000 -c:a aac -b:a 160k -ac 2 -metadata:s:a:0 language=eng goodmkv.mkv &
f $(vid 1920x1080 20) $(snd) -vf "tinterlace=interleave_top,setfield=tff" -c:v libx264 -preset veryfast -crf 26 -pix_fmt yuv420p -flags +ildct+ilme -x264opts tff=1 -c:a ac3 -ac 2 -metadata:s:a:0 language=ger interlaced.mkv &
f -f lavfi -i testsrc2=s=3840x2160:r=25:d=8 -f lavfi -i "anoisesrc=c=pink:r=48000:a=0.3:d=8" -vf "tinterlace=interleave_top,setfield=tff,format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv" -c:v libx264 -preset ultrafast -crf 30 -flags +ildct+ilme -x264opts tff=1 -c:a ac3 -ac 6 -metadata:s:a:0 language=eng uhdihdr.mkv &
f $(vid) $(snd) $(snd 0.3 20 2) -filter_complex "[1:a]pan=2.1|c0=c0|c1=c0|c2=0.3*c0[a];[2:a]pan=6.1|c0=c0|c1=c0|c2=c0|c3=0.2*c0|c4=c0|c5=c0|c6=c0[b]" -map 0 -map "[a]" -map "[b]" $V8 -c:a flac -metadata:s:a:0 language=ger -metadata:s:a:1 language=eng odd.mkv &
f $(vid) $(snd) $(snd 0.3 20 2) -map 0 -map 1 -map 2 $V8 -c:a ac3 -b:a 192k -ac 2 -metadata:s:a:0 title=Erste -metadata:s:a:1 title=Zweite nolang.mkv &
f $(vid) $(snd) -i a.srt -i a.ass -i p.sup -i a.srt -map 0 -map 1 -map 2 -map 3 -map 4 -map 5 $V8 -c:a ac3 -ac 2 -c:s:0 srt -c:s:1 ass -c:s:2 copy -c:s:3 srt -metadata:s:a:0 language=eng -metadata:s:s:0 language=eng -metadata:s:s:0 title=SDH -disposition:s:0 hearing_impaired -metadata:s:s:1 language=ger -metadata:s:s:2 language=eng -metadata:s:s:3 language=ger -metadata:s:s:3 title=Forced -disposition:s:3 forced allsubs.mkv &
f $(vid 1920x1080 12) $(snd 0.3 12) $V8 -g 50 -c:a ac3 -ac 2 -metadata:s:a:0 language=eng -f mpegts tv.ts &
# An MP4 with one key frame and no language.
f -i gaps.mkv -c copy longgap.mp4 &
# ffmpeg writes the marks for colour only in a second step.
f -i pq8.mkv -c copy -bsf:v h264_metadata=colour_primaries=9:transfer_characteristics=16:matrix_coefficients=9 -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc t1.mkv && mv t1.mkv pq8.mkv
f -i wide.mkv -c copy -bsf:v hevc_metadata=colour_primaries=9:transfer_characteristics=14:matrix_coefficients=9 -color_primaries bt2020 -color_trc bt2020-10 -colorspace bt2020nc t2.mkv && mv t2.mkv wide.mkv
f -i fits.mp4 -c:v copy -af volume=1.2dB -c:a aac -b:a 160k f2.mp4 && mv f2.mp4 fits.mp4 # exactly as loud as wanted
wait
f $(vid 2560x1440 6) $(snd 0.3 6) $V8 -preset ultrafast -c:a aac -ac 2 $E n1440.mkv &
f -f lavfi -i testsrc2=s=3840x2160:r=25:d=6 -f lavfi -i anoisesrc=c=pink:r=48000:a=0.3:d=6 -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv" -c:v libx265 -preset ultrafast -x265-params "log-level=none:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50):max-cll=1000,400" -c:a ac3 -ac 6 $E n4khdr.mkv &
f $(vid 1280x720 8) $(snd 0.3 8) -c:v libsvtav1 -preset 12 -crf 40 -c:a libopus -ac 2 $E nav1.mkv &
f $(vid 1280x720 8) $(snd 0.3 8) -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 1M -c:a libopus -ac 2 $E nvp9.webm &
f $(vid 7680x4320 2) $(snd 0.3 2) $V8 -preset ultrafast -c:a aac -ac 2 $E n8k.mkv &
f $(vid 1278x534 10) $(snd 0.3 10) -vf "format=yuv444p,crop=1277:533:0:0:exact=1" -c:v libx264 -preset veryfast -pix_fmt yuv444p -c:a aac -ac 2 $E nodd.mkv &
f $(vid 720x1280 10) $(snd 0.3 10) $V8 -c:a aac -ac 2 $E nupright.mkv &
f $(vid 1280x720 10) $(snd 0.3 10) -map 0:v -map 0:v -map 1:a $V8 -c:a aac -ac 2 $E ntwice.mkv &
f $(vid 1280x720 10) $(snd 0.3 10) -map 0:v -map 1:a -map 1:a $V8 -c:a ac3 -b:a 192k -ac 2 $E -metadata:s:a:1 language=eng ntwicesound.mkv &
f $(vid 640x640 1) -frames:v 1 cover.jpg
wait
FONT=$(find /usr/share/fonts -name '*.ttf' | head -1)
f $(vid) $(snd) -i ch.txt -map 0 -map 1 -map_chapters 2 $V8 -c:a ac3 -ac 2 $E -metadata title="A.Film.2020.1080p.WEB.x264" -metadata:s:v:0 title="Some.Release.Name.1080p" -metadata:s:a:0 title="A.Film.2020.1080p.WEB.x264" ntitles0.mkv
f -i ntitles0.mkv -attach cover.jpg -metadata:s:t mimetype=image/jpeg -metadata:s:t filename=cover.jpg -map 0 -map_chapters 0 -c copy ncover.mkv && mv ntitles0.mkv ntitles.mkv
f -i fits.mp4 -i cover.jpg -map 0 -map 1 -c copy -disposition:v:1 attached_pic ncover.mp4 &
f $(vid 1280x720 10) $(snd 0.3 10) $(snd 0.2 10 2) $(snd 0.2 10 3) -i a.srt -map 0 -map 1 -map 2 -map 3 -map 4 $V8 -c:a ac3 -ac 2 -c:s srt -metadata:s:a:0 language=fra -metadata:s:a:1 language=nld -metadata:s:a:2 language=zho -metadata:s:s:0 language=fr nlang.mkv &
f $(vid 1280x720 10) $(snd 0.3 10) $(snd 0.2 10 2) -map 0 -map 1 -map 2 $V8 -c:a ac3 -ac 2 $E -metadata:s:a:1 language=ger -metadata:s:a:1 title="Director's Commentary" ncomment.mkv &
f $(vid 1280x720 10) $(snd 0.3 10) -i a.ass -map 0 -map 1 -map 2 $V8 -c:a aac -ac 2 -c:s ass $E -metadata:s:s:0 language=eng -attach "$FONT" -metadata:s:t mimetype=application/x-truetype-font -metadata:s:t filename=f.ttf nfonts.mkv &
f -f lavfi -i testsrc2=s=720x576:r=50:d=20 $(snd) -vf "tinterlace=interleave_top,setfield=prog" -c:v mpeg4 -vtag XVID -flags +ildct+ilme -b:v 3M -c:a libmp3lame -ac 2 nhidden.avi & # interlaced, but it does not say so
f $(vid 1280x720 10) $(snd 0.3 10) -c:v wmv2 -b:v 2M -c:a wmav2 -ac 2 nold.wmv &
f $(vid 1920x1080 10) $(snd 0.3 10) -vf noise=alls=25:allf=t -c:v libx264 -preset veryfast -b:v 5M -maxrate 6M -bufsize 8M -pix_fmt yuv420p -g 50 -c:a aac -ac 2 $E n5m.mkv &
f $(vid 1280x720 8) $(snd 0.3 8) $(snd 0.2 8 2) -map 0 -map 1 -map 1 -map 2 -map 2 -map 1 -map 2 -map 2 -map 1 $V8 -c:a ac3 -b:a 192k -ac 2 -c:a:2 flac -ac:a:1 6 -b:a:1 448k -ac:a:4 6 -b:a:4 448k -c:a:3 aac \
  -metadata:s:a:0 language=ger -metadata:s:a:1 language=eng -metadata:s:a:2 language=eng -metadata:s:a:4 language=ger -metadata:s:a:5 language=spa -metadata:s:a:6 language=chi -metadata:s:a:7 language=eng -disposition:a:7 comment nmany.mkv &
wait
# damaged time stamps: a hole and a jump back in the middle of a transport stream
f $(vid 1280x720 20) $(snd 0.3 20) $V8 -g 50 -c:a ac3 -ac 2 $E -f mpegts t.ts; f -ss 0 -t 8 -i t.ts -c copy -f mpegts t1.ts; f -ss 8 -i t.ts -c copy -f mpegts t2.ts; cat t1.ts t2.ts > ndamaged.ts; rm -f t.ts t1.ts t2.ts
ls n* | tr '\n' ' '
# AV1 with 60 pictures a second and few bits, with and without sound; and a picture that ends long before the sound
f -f lavfi -i testsrc2=s=1280x720:r=60000/1001:d=20 -vf noise=alls=12:allf=t -c:v libsvtav1 -preset 10 -crf 55 nav60.mkv &
f -f lavfi -i testsrc2=s=1280x720:r=60000/1001:d=20 $(snd 0.3 20) -vf noise=alls=12:allf=t -c:v libsvtav1 -preset 10 -crf 55 -c:a libopus -b:a 96k -ac 2 $E nav60sound.mkv &
f $(vid 1280x720 10) $(snd 0.3 20) $V8 -g 9999 -keyint_min 9999 -sc_threshold 0 -c:a aac -ac 2 $E nshort.mkv &
wait; ls nav60* nshort*
