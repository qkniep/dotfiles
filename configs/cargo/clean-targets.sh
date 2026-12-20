# shellcheck shell=bash
# Deletes cargo's build output that nothing used for some days, in every
# target/ below the given directories: the profiles (target/debug, …) and the
# docs. The checkouts stay, and so does anything else in a target/, such as logs
# or recordings. Only lists what it would delete, unless told to --delete.
#
# Agents' worktrees need this: each builds a target/ of its own, tens of GB, that
# outlives the work in it.
#
# usage: clean-targets [--delete] [--days N] [--warn-below GB] <directory>...
#   --days N         how long nothing may have used the output (default: 3)
#   --warn-below GB  also show a notification on Windows if C: has less free.
#                    WSL's disk is a file on C:, and WSL dies once C: is full.

delete=0 days=3 warn_below=0
while [[ ${1-} == --* ]]; do
	case $1 in
	--delete) delete=1 ;;
	--days) days=${2:?} && shift ;;
	--warn-below) warn_below=${2:?} && shift ;;
	*) echo "clean-targets: unknown option $1" >&2 && exit 2 ;;
	esac
	shift
done
[[ $days =~ ^[0-9]+$ && $warn_below =~ ^[0-9]+$ && $# -gt 0 ]] || {
	echo "usage: clean-targets [--delete] [--days N] [--warn-below GB] <directory>..." >&2
	exit 2
}

# Prints cargo's output directories below the target/ $1, which may hold other
# target directories (--target-dir target/x) and platforms. Cargo leaves its lock
# in each, and nothing else does.
outputs() {
	find "$1" -mindepth 2 -maxdepth 4 -type f \
		\( -name .cargo-lock -o -name .cargo-build-lock -o -path '*/doc/.lock' \) \
		-printf '%h\0' | sort -zu
}

# Whether no file below $1 was written or read lately. Reading counts because a
# build that finds everything fresh, or running a test binary, writes nothing.
idle() {
	local recent
	recent=$(find "$1" -type f \
		\( -newermt "$days days ago" -o -newerat "$days days ago" \) -print -quit) || return 1
	[[ -z $recent ]]
}

# Whether a process runs from, runs in, or has open something below $1.
in_use() {
	# Processes that exit meanwhile make find fail.
	{ find /proc/[0-9]*/{cwd,exe,fd} -type l -printf '%l\n' 2>/dev/null || true; } |
		dir="$1/" awk 'index($0 "/", ENVIRON["dir"]) == 1 { n++ } END { exit !n }'
}

# Prints $1, in KiB, as e.g. 12G.
human() {
	numfmt --from-unit=1024 --to=iec "$1"
}

total=0
while IFS= read -r -d '' target; do
	while IFS= read -r -d '' output; do
		[[ -d $output ]] || continue # gone with the one around it
		idle "$output" || continue
		# Build output is never tracked; if git does not ignore it, it is not that.
		git -C "${target%/*}" check-ignore -q "$output" 2>/dev/null || continue
		if in_use "$output"; then continue; fi
		size=$(du -sk "$output" | cut -f1)
		if ((delete)); then
			rm -rf -- "$output" || continue
			verb=deleted
		else
			verb="would delete"
		fi
		total=$((total + size))
		echo "$verb $(human "$size")  $output"
	done < <(outputs "$target")
done < <(find "$@" -xdev \( -name .git -o -name node_modules \) -prune \
	-o -type d -name target -prune -print0)
echo "$(human "$total") in total, unused for $days days"

((warn_below)) || exit 0
free=$(($(df -k --output=avail /mnt/c | tail -n 1) / 1048576))
((free < warn_below)) || exit 0
echo "C: has only $free GB free"
/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -Command "
	\$manager = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
	\$toast = \$manager::GetTemplateContent('ToastText02')
	\$text = \$toast.GetElementsByTagName('text')
	[void]\$text.Item(0).AppendChild(\$toast.CreateTextNode('C: has only $free GB free'))
	[void]\$text.Item(1).AppendChild(\$toast.CreateTextNode('WSL crashes when it is full. Free some space, or run clean-targets.'))
	\$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe'
	\$manager::CreateToastNotifier(\$app).Show([Windows.UI.Notifications.ToastNotification]::new(\$toast))"
