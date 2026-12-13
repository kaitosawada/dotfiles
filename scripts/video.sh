# Compress a video to H.264/AAC MP4 at or below a target size,
# or encode the X (Twitter) high-quality upload preset.
#
# Usage: video [-s FACTOR] [-t RATE] <input> <max-mb|x> [output.mp4]

usage() {
  echo "使い方: video [-s 倍率] [-t 速度] <入力> <最大MB|x> [出力.mp4]" >&2
  echo "  入力を H.264/AAC の MP4 に変換し、最大MBバイト以下に収めます。" >&2
  echo "  最大MB の代わりに x を指定すると、X (Twitter) 向けの高画質プリセットで出力します。" >&2
  echo "  -s, --scale 倍率  解像度を倍率で拡大縮小します (例: 1/2, 0.5, 2)。" >&2
  echo "  -t, --speed 速度  再生速度を倍率で変更します (例: 2 で2倍速)。" >&2
  echo "  出力省略時: 入力と同じ場所に <ファイル名>-<最大MB>mb.mp4 (x の場合は <ファイル名>-x.mp4)。" >&2
  exit 2
}

file_size() {
  if stat -c%s "$1" >/dev/null 2>&1; then
    stat -c%s "$1"
  else
    stat -f%z "$1"
  fi
}

human_mb() {
  awk -v s="$1" 'BEGIN { printf "%.2f", s / 1024 / 1024 }'
}

scale=
speed=
positionals=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -s | --scale)
      if [[ $# -lt 2 ]]; then
        usage
      fi
      scale=$2
      shift 2
      ;;
    -s=* | --scale=*)
      scale=${1#*=}
      shift
      ;;
    -t | --speed)
      if [[ $# -lt 2 ]]; then
        usage
      fi
      speed=$2
      shift 2
      ;;
    -t=* | --speed=*)
      speed=${1#*=}
      shift
      ;;
    -h | --help)
      usage
      ;;
    -*)
      echo "video: unknown option: $1" >&2
      usage
      ;;
    *)
      positionals+=("$1")
      shift
      ;;
  esac
done

if [[ ${#positionals[@]} -lt 1 ]]; then
  usage
fi

input=${positionals[0]}
max_mb=${positionals[1]:-}
xmode=0
case "$max_mb" in
  x | X | twitter | x-twitter)
    xmode=1
    max_mb=
    ;;
esac
if [[ "$xmode" -eq 0 && -z "$max_mb" ]]; then
  usage
fi

scale_val=
scale_tag=
if [[ -n "$scale" ]]; then
  if ! awk -v f="$scale" 'BEGIN { exit !(f ~ /^[0-9]+(\.[0-9]+)?(\/[0-9]+(\.[0-9]+)?)?$/) }'; then
    echo "video: invalid scale: $scale" >&2
    exit 1
  fi
  scale_val=$(awk -v f="$scale" 'BEGIN { split(f, a, "/"); d = (a[2] == "" ? 1 : a[2]); printf "%.6f", a[1] / d }')
  if ! awk -v v="$scale_val" 'BEGIN { exit !(v > 0) }'; then
    echo "video: scale must be positive: $scale" >&2
    exit 1
  fi
  scale_tag=s${scale//\//_}
fi

speed_val=
speed_tag=
if [[ -n "$speed" ]]; then
  if ! awk -v f="$speed" 'BEGIN { exit !(f ~ /^[0-9]+(\.[0-9]+)?$/ && f > 0) }'; then
    echo "video: invalid speed: $speed" >&2
    exit 1
  fi
  speed_val=$speed
  speed_tag=x${speed}
fi

if [[ "$xmode" -eq 0 ]] && ! awk -v n="$max_mb" 'BEGIN { exit !(n ~ /^[0-9]+(\.[0-9]+)?$/ && n > 0) }'; then
  echo "video: max-mb must be a positive number" >&2
  exit 1
fi

if [[ ! -f "$input" ]]; then
  echo "video: input not found: $input" >&2
  exit 1
fi

stem=${input##*/}
stem=${stem%.*}
input_dir=$(dirname "$input")
if [[ "$xmode" -eq 1 ]]; then
  suffix=x
else
  suffix=${max_mb}mb
fi
if [[ -n "$scale_tag" ]]; then
  suffix=${suffix}-${scale_tag}
fi
if [[ -n "$speed_tag" ]]; then
  suffix=${suffix}-${speed_tag}
fi
output=${positionals[2]:-"$input_dir/${stem}-${suffix}.mp4"}

if [[ -e "$output" && ! -f "$output" ]]; then
  echo "video: output is not a regular file: $output" >&2
  exit 1
fi
mkdir -p "$(dirname "$output")"

duration=$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$input")
if [[ -z "$duration" || "$duration" == "N/A" ]]; then
  echo "video: could not read duration from $input" >&2
  exit 1
fi

if [[ -n "$speed_val" ]]; then
  duration=$(awk -v d="$duration" -v s="$speed_val" 'BEGIN { printf "%.6f", d / s }')
fi

height=$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of default=noprint_wrappers=1:nokey=1 "$input")
if [[ -z "$height" || "$height" == "N/A" ]]; then
  echo "video: no video stream in $input" >&2
  exit 1
fi

source_fps=$(ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate -of default=noprint_wrappers=1:nokey=1 "$input")
fps_rate=$(awk -v f="$source_fps" 'BEGIN {
  split(f, a, "/")
  d = (a[2] == "" ? 1 : a[2] + 0)
  if (a[1] + 0 <= 0 || d <= 0) exit
  printf "%.3f", (a[1] + 0) / d
}')

fps=
if [[ -n "$speed_val" && -n "$fps_rate" ]]; then
  fps=$(awk -v f="$fps_rate" -v s="$speed_val" 'BEGIN { printf "%.6f", f * s }')
fi

is_hdr=0
transfer=$(ffprobe -v error -select_streams v:0 -show_entries stream=color_transfer -of default=noprint_wrappers=1:nokey=1 "$input")
case "$transfer" in
  smpte2084 | arib-std-b67)
    is_hdr=1
    ;;
esac

audio_idx=$(ffprobe -v error -select_streams a:0 -show_entries stream=index -of csv=p=0 "$input" || true)
has_audio=0
if [[ -n "$audio_idx" ]]; then
  has_audio=1
fi

target_bytes=$(awk -v mb="$max_mb" 'BEGIN { printf "%.0f", mb * 1024 * 1024 }')
current=$(file_size "$input")

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
tmpout=$tmpdir/out.mp4
passlog=$tmpdir/pass

try_remux() {
  ffmpeg -y -hide_banner -loglevel error \
    -i "$input" -c copy -movflags +faststart "$tmpout" || return 1
  local s
  s=$(file_size "$tmpout")
  [[ "$s" -le "$target_bytes" ]]
}

if [[ -z "$scale_val" && -z "$speed_val" && "$current" -le "$target_bytes" ]] && try_remux; then
  mv -f "$tmpout" "$output"
  echo "Wrote $output ($(human_mb "$(file_size "$output")") MB, remux)"
  exit 0
fi

audio_k=0
if [[ "$has_audio" -eq 1 ]]; then
  audio_k=128
  if awk -v mb="$max_mb" 'BEGIN { exit !(mb < 8) }'; then
    audio_k=64
  fi
fi

video_k=$(awk -v target="$target_bytes" -v dur="$duration" -v ak="$audio_k" '
  BEGIN {
    usable_k = (target * 0.93 * 8) / dur / 1000
    vk = usable_k - ak
    if (vk < 50) vk = 50
    printf "%.0f", vk
  }
')

vf=()
if [[ -n "$speed_val" ]]; then
  vf+=("setpts=PTS/${speed_val}")
fi
if [[ -n "$scale_val" ]]; then
  vf+=("scale=trunc(iw*${scale_val}/2)*2:trunc(ih*${scale_val}/2)*2")
elif [[ "$video_k" -lt 400 && "$height" -gt 480 ]]; then
  vf+=("scale=-2:480")
elif [[ "$video_k" -lt 800 && "$height" -gt 720 ]]; then
  vf+=("scale=-2:720")
fi

vf_args=()
if [[ ${#vf[@]} -gt 0 ]]; then
  vf_args=(-vf "$(
    IFS=,
    echo "${vf[*]}"
  )")
fi

atempo_chain() {
  awk -v r="$1" 'BEGIN {
    while (r > 2) { printf "atempo=2,"; r = r / 2 }
    while (r < 0.5) { printf "atempo=0.5,"; r = r * 2 }
    printf "atempo=%.6f", r
  }'
}

encode() {
  local vk=$1
  local buf=$((vk * 2))
  local audio_args=()
  local af_args=()
  local fps_args=()

  if [[ -n "$fps" ]]; then
    fps_args=(-r "$fps")
  fi

  if [[ "$has_audio" -eq 1 ]]; then
    if [[ -n "$speed_val" ]]; then
      af_args=(-af "$(atempo_chain "$speed_val")")
    fi
    audio_args=(-c:a aac -b:a "${audio_k}k" -ac 2 "${af_args[@]}")
  else
    audio_args=(-an)
  fi

  echo "video: pass 1/2 (${vk} kbps video, ${audio_k} kbps audio)" >&2
  ffmpeg -y -hide_banner -loglevel error -stats \
    -i "$input" \
    -c:v libx264 -preset medium -profile:v high \
    -b:v "${vk}k" -maxrate "${vk}k" -bufsize "${buf}k" \
    -pix_fmt yuv420p \
    "${vf_args[@]}" \
    "${fps_args[@]}" \
    -pass 1 -passlogfile "$passlog" \
    -an -f null /dev/null

  echo "video: pass 2/2" >&2
  ffmpeg -y -hide_banner -loglevel error -stats \
    -i "$input" \
    -c:v libx264 -preset medium -profile:v high \
    -b:v "${vk}k" -maxrate "${vk}k" -bufsize "${buf}k" \
    -pix_fmt yuv420p \
    -movflags +faststart \
    "${vf_args[@]}" \
    "${fps_args[@]}" \
    -pass 2 -passlogfile "$passlog" \
    "${audio_args[@]}" \
    "$tmpout"
}

# X (Twitter) 高画質プリセット。
# 仕様: https://developer.x.com/en/docs/x-api/media/quickstart/media-upload (2026時点)
#   MP4 / H.264 High / yuv420p / progressive / closed GOP / AAC-LC stereo
#   最大 512MB, 無課金は 140 秒まで, 1080p で 6-10 Mbps が画質のスイートスポット
x_encode() {
  local max_bytes=$((512 * 1024 * 1024))
  local max_seconds=140
  local rate gop vf_list=()

  if [[ "$is_hdr" -eq 1 ]]; then
    echo "video: HDR 入力を SDR (bt709) にトーンマップします" >&2
    vf_list+=("zscale=t=linear:npl=100")
    vf_list+=("format=gbrpf32le")
    vf_list+=("zscale=p=bt709")
    vf_list+=("tonemap=tonemap=hable:desat=0")
    vf_list+=("zscale=t=bt709:m=bt709:r=tv")
  fi
  if [[ -n "$speed_val" ]]; then
    vf_list+=("setpts=PTS/${speed_val}")
  fi
  if [[ -n "$scale_val" ]]; then
    vf_list+=("scale=trunc(iw*${scale_val}/2)*2:trunc(ih*${scale_val}/2)*2")
  fi
  # 拡大はせず、X の上限 (横 1920x1200 / 縦 1200x1920) に収める。
  # iw/ih は回転メタデータ適用後のフレームサイズなので、縦動画も正しく判定できる。
  vf_list+=("scale='if(gte(iw,ih),min(iw,1920),min(iw,1200))':'if(gte(iw,ih),min(ih,1200),min(ih,1920))':force_original_aspect_ratio=decrease")
  vf_list+=("scale=trunc(iw/2)*2:trunc(ih/2)*2")
  vf_list+=("setsar=1")

  if [[ -n "$fps_rate" ]]; then
    rate=$(awk -v f="$fps_rate" -v s="${speed_val:-1}" 'BEGIN {
      r = f * s
      if (r > 60) r = 60
      if (r < 1) r = 1
      printf "%.3f", r
    }')
  else
    rate=30
  fi
  # CFR に正規化 (X は固定フレームレートを要求)
  vf_list+=("fps=${rate}")
  vf_list+=("format=yuv420p")
  gop=$(awk -v r="$rate" 'BEGIN { g = int(r * 2 + 0.5); if (g < 1) g = 1; printf "%d", g }')

  local vf_arg
  vf_arg=$(
    IFS=,
    echo "${vf_list[*]}"
  )

  local audio_args=()
  if [[ "$has_audio" -eq 1 ]]; then
    audio_args=(-c:a aac -b:a 192k -ar 48000 -ac 2)
    if [[ -n "$speed_val" ]]; then
      audio_args+=(-af "$(atempo_chain "$speed_val")")
    fi
  else
    audio_args=(-an)
  fi

  echo "video: X (Twitter) 向けにエンコード中 (CRF 19, 上限 10 Mbps)" >&2
  ffmpeg -y -hide_banner -loglevel error -stats \
    -i "$input" \
    -vf "$vf_arg" \
    -c:v libx264 -preset slow -profile:v high -level:v 4.2 \
    -crf 19 -maxrate 10M -bufsize 20M \
    -pix_fmt yuv420p \
    -g "$gop" -keyint_min "$gop" -sc_threshold 0 -flags +cgop \
    -x264-params "colorprim=bt709:transfer=bt709:colormatrix=bt709" \
    -color_range tv \
    "${audio_args[@]}" \
    -movflags +faststart \
    "$tmpout"

  local out_size out_dims out_rate out_kbps
  out_size=$(file_size "$tmpout")
  if [[ "$out_size" -gt "$max_bytes" ]]; then
    echo "video: $(human_mb "$out_size") MB は X の上限 512MB を超えています。-t で速度を上げるか -s で縮小してください。" >&2
    exit 1
  fi

  out_dims=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$tmpout")
  out_rate=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of default=noprint_wrappers=1:nokey=1 "$tmpout")
  out_kbps=$(awk -v s="$out_size" -v d="$duration" 'BEGIN { if (d > 0) printf "%.0f", s * 8 / d / 1000 }')

  if awk -v d="$duration" -v m="$max_seconds" 'BEGIN { exit !(d > m) }'; then
    echo "video: $(printf '%.0f' "$duration") 秒は無課金アカウントの上限 140 秒を超えています (X Premium なら投稿可)。" >&2
  fi

  mv -f "$tmpout" "$output"
  echo "Wrote $output (${out_dims}, ${out_rate} fps, $(human_mb "$out_size") MB, ${out_kbps} kbps, $(printf '%.1f' "$duration") 秒)"
}

if [[ "$xmode" -eq 1 ]]; then
  x_encode
  exit 0
fi

attempt=1
max_attempts=3
while [[ "$attempt" -le "$max_attempts" ]]; do
  encode "$video_k"
  out_size=$(file_size "$tmpout")
  if [[ "$out_size" -le "$target_bytes" ]]; then
    mv -f "$tmpout" "$output"
    echo "Wrote $output ($(human_mb "$out_size") MB)"
    exit 0
  fi

  if [[ "$attempt" -eq "$max_attempts" ]]; then
    echo "video: still $(human_mb "$out_size") MB after ${max_attempts} attempts (target ${max_mb} MB)" >&2
    exit 1
  fi

  video_k=$(awk -v vk="$video_k" -v out="$out_size" -v target="$target_bytes" '
    BEGIN {
      next_vk = vk * (target / out) * 0.92
      if (next_vk < 50) next_vk = 50
      printf "%.0f", next_vk
    }
  ')
  echo "video: $(human_mb "$out_size") MB over target, retrying at ${video_k} kbps" >&2
  attempt=$((attempt + 1))
done
