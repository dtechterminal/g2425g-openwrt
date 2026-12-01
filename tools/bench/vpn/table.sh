#!/bin/sh
# Print RESULT lines (from box-bench.sh / run-all.sh) as a table.
#   table.sh results-file...
# busy% per CPU (softirq % in brackets) over the middle of each run;
# total = sum of the four CPUs (400 = all busy); /100Mb = total per 100 Mbit/s.
awk -F'|' '
BEGIN { printf "%-52s %3s %8s %6s  %-10s %-10s %-10s %-10s %6s %8s\n",
	"case", "P", "Mbit/s", "loss%", "CPU0", "CPU1", "CPU2", "CPU3", "total", "/100Mb" }
$1 == "RESULT" {
	tot = $6 + $7 + $8 + $9
	per = ($4 > 0) ? sprintf("%.0f", tot * 100 / $4) : "-"
	printf "%-52s %3s %8s %6s  %-10s %-10s %-10s %-10s %6d %8s\n", $2, $3, $4, $5,
		$6 "(" $10 ")", $7 "(" $11 ")", $8 "(" $12 ")", $9 "(" $13 ")", tot, per
}' "$@"
