# End-to-end CLI timings. Both implementations read and write real files.
use strict;
use warnings;
use File::Compare qw(compare);
use File::Temp qw(tempdir);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

my $dir = tempdir(CLEANUP => 1);
my $tool = 'tools/bin/zstd_file';
my $input = "$dir/plain";
open my $out, '>:raw', $input or die $!;
my @sources = @ARGV ? @ARGV : sort glob('src/*.adb');
for my $name (@sources) {
    open my $in, '<:raw', $name or die $!;
    print {$out} $_ while <$in>;
}
close $out or die $!;
my $mib = (-s $input) / 1048576;
die "empty benchmark input\n" unless $mib;
my $runs = $ENV{ZSTD_BENCH_RUNS} // 3;
die "ZSTD_BENCH_RUNS must be a positive odd integer\n"
    unless $runs =~ /\A[1-9][0-9]*\z/ && $runs % 2;
my $fast = $ENV{ZSTD_FAST_LEVELS} // 0;
die "ZSTD_FAST_LEVELS must be 0 or 1\n" unless $fast =~ /\A[01]\z/;
my @levels = $fast ? (-1, 1, 2, 3, 4, 5) : (1, 3, 10);
if (defined $ENV{ZSTD_LEVELS}) {
    my %seen;
    @levels = split /,/, $ENV{ZSTD_LEVELS}, -1;
    die "ZSTD_LEVELS expects distinct levels from -131072 through 22, separated by commas\n"
        if !@levels || grep { !/\A(?:0|-?[1-9][0-9]{0,5})\z/ || $_ < -131072 || $_ > 22 || $seen{$_}++ } @levels;
}
my $window = $ENV{ZSTD_WINDOW_LOG};
die "ZSTD_WINDOW_LOG must be 17 through 23 for the file decoder\n"
    if defined $window && $window !~ /\A(?:1[7-9]|2[0-3])\z/;
my $frames = $ENV{ZSTD_DECODE_FRAMES} // 1;
my $parallel = $ENV{ZSTD_PARALLEL_DECODE} // 0;
die "ZSTD_PARALLEL_DECODE must be 0 or 1\n" unless $parallel =~ /\A[01]\z/;
my $workers = $ENV{ZSTD_DECODE_WORKERS} // ($parallel ? 3 : 1);
die "ZSTD_DECODE_WORKERS must be 1 through 16\n" unless $workers =~ /\A(?:[1-9]|1[0-6])\z/;
my $rss = $ENV{ZSTD_BENCH_RSS} // 0;
die "ZSTD_BENCH_RSS must be 0 or 1\n" unless $rss =~ /\A[01]\z/;
die "ZSTD_BENCH_RSS requires GNU time on Linux\n" if $rss && ($^O ne 'linux' || !-x '/usr/bin/time');
my $cross = $ENV{ZSTD_CROSS_DECODE} // 0;
die "ZSTD_CROSS_DECODE must be 0 or 1\n" unless $cross =~ /\A[01]\z/;
die "ZSTD_DECODE_FRAMES must be positive and fit the 256 MiB decode limit\n"
    unless $frames =~ /\A[1-9][0-9]*\z/ && $frames * $mib <= 256;

# Prepare concatenated frames and the matching plaintext outside the timer.
sub repeat_file {
    my ($path) = @_;
    return $path if $frames == 1;
    open my $in, '<:raw', $path or die $!;
    my $data = do { local $/; <$in> };
    close $in or die $!;
    open my $copies, '>:raw', "$path.multi" or die $!;
    for (1 .. $frames) {
        print {$copies} $data or die $!;
    }
    close $copies or die $!;
    return "$path.multi";
}
my $expected = repeat_file($input);
my $limit = $ENV{ZSTD_MAX_SIZE_RATIO} // 1.8;
my $min_encode = $ENV{ZSTD_MIN_ENCODE_MIB} // 0.5;
my $min_decode = $ENV{ZSTD_MIN_DECODE_MIB} // 1.0;
my $encode_ratio = $ENV{ZSTD_MIN_ENCODE_RATIO} // 0;
my $decode_ratio = $ENV{ZSTD_MIN_DECODE_RATIO} // 0;
for ($limit, $min_encode, $min_decode, $encode_ratio, $decode_ratio) {
    die "invalid benchmark threshold\n" unless /\A[0-9]+(?:\.[0-9]+)?\z/;
}
die "ZSTD_MIN_DECODE_RATIO requires ZSTD_CROSS_DECODE=1\n" if $decode_ratio > 0 && !$cross;
my %peak;
sub destination {
    my ($command) = @_;
    return $command->[1] =~ /\A(?:level|workers)\z/ ? $command->[3] : $command->[-1];
}
# Alternate which encoder runs first. Keep each final file for decoding.
sub measure {
    my @commands = @_;
    my @times;
    for my $run (1 .. $runs) {
        for my $i (0 .. $#commands) {
            my $slot = $run % 2 ? $i : $#commands - $i;
            my @command = @{$commands[$slot]};
            my $destination = destination(\@command);
            my $start = clock_gettime(CLOCK_MONOTONIC);
            system @command and die "@command failed";
            push @{$times[$slot]}, clock_gettime(CLOCK_MONOTONIC) - $start;
            if ($run < $runs) { unlink $destination or die $! }
        }
    }
    # Run memory measurements separately so GNU time never enters the timed runs.
    if ($rss) {
        for my $command (@commands) {
            my @copy = @$command;
            my $dest = destination($command);
            $copy[$copy[1] =~ /\A(?:level|workers)\z/ ? 3 : -1] = "$dir/rss-output";
            system '/usr/bin/time', '-f', '%M', '-o', "$dir/rss", @copy and die "memory measurement failed";
            open my $report, '<', "$dir/rss" or die $!;
            $peak{$dest} = 0 + <$report>;
            unlink "$dir/rss-output" or die $!;
        }
    }
    return map { $mib / (sort { $a <=> $b } @$_)[int($runs / 2)] } @times;
}
sub decode {
    my ($decoder, $path) = @_;
    my @names = $cross ? ($decoder, $decoder eq 'ada' ? 'reference' : 'ada') : ($decoder);
    my @rates = measure(map {
        $_ eq 'ada'
            ? [$tool, 'workers', $path, "$dir/$_-restored", $workers]
            : ['zstd', '-qd', $path, '-o', "$dir/$_-restored"]
    } @names);
    for my $name (@names) {
        my $out = "$dir/$name-restored";
        die "$name decoded $path incorrectly" if compare($expected, $out);
        unlink $out or die $!;
    }
    return map { $frames * $_ } @rates;
}
print "level,implementation,bytes,encode_MiB_s,decode_MiB_s",
    ($cross ? ",cross_decode_MiB_s" : ""), ($rss ? ",encode_KiB,decode_KiB" : ""), "\n";
for my $level (@levels) {
    my $ref = "$dir/ref-$level";
    my $ada = "$dir/ada-$level";
    my $flag = $level < 0 ? '--fast=' . (-$level) : '-' . ($level || 3);
    my ($re, $ae) = measure(
        ['zstd', '-q', '--single-thread', ($level >= 20 ? '--ultra' : ()), $flag,
         (defined $window ? "--zstd=wlog=$window" : ()), $input, '-o', $ref],
        [$tool, 'level', $input, $ada, $level, (defined $window ? $window : ())]);
    my $ref_input = repeat_file($ref);
    my ($rd, $ada_on_ref) = decode('reference', $ref_input);
    my $ref_mem = $rss ? join(",", "", $peak{$ref}, $peak{"$dir/reference-restored"}) : "";
    my $ada_input = repeat_file($ada);
    my ($ad, $ref_on_ada) = decode('ada', $ada_input);
    my $ada_mem = $rss ? join(",", "", $peak{$ada}, $peak{"$dir/ada-restored"}) : "";
    my $ref_cross = $cross ? sprintf(",%.2f", $ref_on_ada) : "";
    my $ada_cross = $cross ? sprintf(",%.2f", $ada_on_ref) : "";
    printf "%d,reference,%d,%.2f,%.2f%s%s\n", $level, -s $ref, $re, $rd, $ref_cross, $ref_mem;
    printf "%d,ada,%d,%.2f,%.2f%s%s\n", $level, -s $ada, $ae, $ad, $ada_cross, $ada_mem;
    die "size regression at level $level" if -s $ada > $limit * (-s $ref);
    die "throughput regression at level $level" if $ae < $min_encode || $ad < $min_decode;
    die "relative encode regression at level $level\n" if $ae < $encode_ratio * $re;
    die "relative decode regression at level $level\n" if $cross && $ada_on_ref < $decode_ratio * $rd;
    unlink $ref_input or die $!;
    unlink $ada_input or die $!;
    if ($frames > 1) {
        unlink $ref or die $!;
        unlink $ada or die $!;
    }
}
