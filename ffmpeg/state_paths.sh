#!/bin/bash

ffconv_state_paths() {
	local original="${1%/}" state key legacy digest
	[ -n "$original" ] || original=/
	case "$original" in [a-zA-Z]:) original="$original/" ;; esac
	manifest_windows_destination=""
	manifest_legacy_root=""
	case "$OSTYPE" in
		msys*|cygwin*)
			state=$(cygpath -au "${FFCONV_STATE_DIR:-${LOCALAPPDATA}/FFmpegConverter/state}") || return 1
			manifest_windows_destination=$(cygpath -alm "$original") || return 1
			manifest_windows_destination="${manifest_windows_destination%/}"
			key="${manifest_windows_destination,,}"
			legacy=$(printf '%s' "$manifest_windows_destination" | LC_ALL=C tr 'A-Z' 'a-z') || return 1
			;;
		*) state=${FFCONV_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/ffmpeg-converter}; key="$original"; legacy="$key" ;;
	esac
	local hash_bin=sha256sum
	if ! command -v "$hash_bin" >/dev/null 2>&1; then hash_bin='shasum'; fi
	local -a hash_cmd=("$hash_bin")
	[ "$hash_bin" != shasum ] || hash_cmd+=(-a 256)
	digest=$(printf '%s' "$key" | "${hash_cmd[@]}") || return 1
	manifest_root="${state%/}/${digest%% *}"
	if [ "$legacy" != "$key" ]; then
		digest=$(printf '%s' "$legacy" | "${hash_cmd[@]}") || return 1
		# Старый путь читает FFmpeg_Converter_script.sh после вызова этой функции.
		# shellcheck disable=SC2034
		manifest_legacy_root="${state%/}/${digest%% *}"
	fi
}

ffconv_state_report() {
	printf '  Хранилище состояния: %s\n' "$manifest_root"
	local ready=0 pending=0 file
	if [ -d "$manifest_root" ]; then
		while IFS= read -r -d '' file; do
			case "$file" in *.ffconv.upload) pending=$((pending+1)) ;; *.ffconv) ready=$((ready+1)) ;; esac
		done < <(find "$manifest_root" -type f \( -name '*.ffconv' -o -name '*.ffconv.upload' \) -print0)
	fi
	printf '  Манифесты: %s, незавершённые загрузки: %s\n' "$ready" "$pending"
}
