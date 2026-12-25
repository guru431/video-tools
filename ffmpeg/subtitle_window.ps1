function Get-WindowedSubtitle {
	param([string]$Path, [double]$Start, [double]$Length, [double]$Speed)

	$lowerBound = $Start * 1000
	$upperBound = if ($Length -gt 0) { ($Start + $Length) * 1000 } else { [double]::PositiveInfinity }
	$webVtt = [IO.Path]::GetExtension($Path) -ieq '.vtt'
	$separator = if ($webVtt) { '.' } else { ',' }
	$culture = [Globalization.CultureInfo]::InvariantCulture
	$timePattern = '(?:\d+:)?\d{2}:\d{2}[.,]\d{3}'
	$blocks = [regex]::Split([IO.File]::ReadAllText($Path), '\r?\n\s*\r?\n')
	foreach ($block in $blocks) {
		$timing = [regex]::Match($block, "(?m)^(?<start>$timePattern) --> (?<end>$timePattern)")
		if (!$timing.Success) {
			if ($webVtt -and $block) { $block }
			continue
		}
		$startMs, $endMs = foreach ($field in @('start', 'end')) {
			$stamp = $timing.Groups[$field].Value.Replace(',', '.')
			if (($stamp.Split(':')).Count -eq 2) { $stamp = "00:$stamp" }
			$h,$m,$s = $stamp.Split(':')
			(3600 * [double]$h + 60 * [double]$m + [double]::Parse($s,$culture)) * 1000
		}
		if ($startMs -ge $upperBound -or $endMs -le $lowerBound) { continue }
		$newStart = ([Math]::Max($startMs, $lowerBound) - $lowerBound) / $Speed
		$newEnd = ([Math]::Min($endMs, $upperBound) - $lowerBound) / $Speed
		$from, $to = foreach ($ms in @($newStart, $newEnd)) {
			$t = [TimeSpan]::FromMilliseconds($ms)
			'{0:00}:{1:00}:{2:00}{3}{4:000}' -f [Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds, $separator, $t.Milliseconds
		}
		$block.Remove($timing.Index, $timing.Length).Insert($timing.Index, "$from --> $to")
	}
}
