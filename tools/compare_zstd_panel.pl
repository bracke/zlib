# Fixed 18-case file encoding comparison. Run under taskset for CPU affinity.
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(basename);
use File::Compare qw(compare);
use File::Temp qw(tempdir);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

die "usage: perl tools/compare_zstd_panel.pl OLD NEW LOG OUI HTML TYPESCRIPT JSON BIDITEST\n" unless @ARGV == 8;
my ($old, $new, @inputs) = @ARGV;
for ($old, $new) {
    die "missing executable: $_\n" unless -f && -x;
    $_ = abs_path($_);
}
my %seen;
for (@inputs) {
    die "missing or empty input: $_\n" unless -f && -s;
    $_ = abs_path($_);
    die "duplicate input: $_\n" if $seen{$_}++;
}
my $dir = tempdir(CLEANUP => 1);
my $out = "$dir/frame.zst";
my $check = "$dir/plain";
my @totals = (0, 0, 0);
my @wins = (0, 0);
$| = 1;
print "input,level,old_MiB_s,new_MiB_s,stock_MiB_s,old_bytes,new_bytes,stock_bytes\n";
for my $path (@inputs) {
    my $mib = (-s $path) / 1048576;
    for my $level (10 .. 12) {
        my @commands = (
            [$old, 'level', $path, $out, $level, 22],
            [$new, 'level', $path, $out, $level, 22],
            ['zstd', '-q', '--single-thread', '--zstd=wlog=22', "-$level", $path, '-o', $out],
        );
        my (@rates, @sizes);
        for my $run (0 .. 4) {
            for my $i (0 .. 2) {
                my $slot = ($run + $i) % 3;
                my $start = clock_gettime(CLOCK_MONOTONIC);
                system @{$commands[$slot]} and die "encode failed for $path at $level\n";
                push @{$rates[$slot]}, $mib / (clock_gettime(CLOCK_MONOTONIC) - $start);
                if (!$run) {
                    $sizes[$slot] = -s $out;
                    system 'zstd', '-qd', $out, '-o', $check and die "decode failed\n";
                    die "round trip failed for $path at $level\n" if compare($path, $check);
                    unlink $check or die $!;
                }
                die "inconsistent compressed size\n" if $sizes[$slot] != -s $out;
                unlink $out or die $!;
            }
        }
        my @median = map { (sort { $a <=> $b } @$_)[2] } @rates;
        for my $slot (0, 1) {
            ++$wins[$slot] if $median[$slot] > $median[2];
        }
        $totals[$_] += $sizes[$_] for 0 .. 2;
        my $name = basename($path);
        $name =~ s/"/""/g;
        printf qq{"%s",%d,%.4f,%.4f,%.4f,%d,%d,%d\n}, $name, $level, @median, @sizes;
    }
}
print STDERR "Faster than stock: old $wins[0]/18, new $wins[1]/18\n";
print STDERR "Compressed bytes: old $totals[0], new $totals[1], stock $totals[2]\n";
