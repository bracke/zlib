# End-to-end file benchmarks from the repository root. All outputs live
# under a fresh directory. Check both native and reference decoders.
use strict;
use warnings;
use File::Compare qw(compare);
use File::Temp qw(tempdir);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

my $dir = tempdir(CLEANUP => 1);
my $tool = 'tools/bin/codec_interop_check';
my $zstd = 'tools/bin/zstd_file';
my $runs = $ENV{XZ_BENCH_RUNS} // 3;
my $baseline = $ENV{XZ_BASELINE};
my $level = $ENV{XZ_BENCH_LEVEL} // 3;
die "XZ_BENCH_LEVEL requires a level from 1 to 9\n"
    if exists $ENV{XZ_BENCH_LEVEL} && $level !~ /^[1-9]$/;
die "XZ_BASELINE must name an executable\n" if defined $baseline && !(-f $baseline && -x _);
die "XZ_BENCH_RUNS must be a positive odd integer\n" unless $runs =~ /^[1-9][0-9]*$/ && $runs % 2;
my @sets = @ARGV ? (['custom', @ARGV]) :
    (['ada', sort glob 'src/*.adb'], ['docs', sort glob 'docs/*.md'], ['binary', $baseline // $tool]);

sub timed {
    my ($dest, @cmd) = @_;
    my $start = clock_gettime(CLOCK_MONOTONIC);
    if ($cmd[0] eq 'xz' || $cmd[0] eq 'zstd') {
        open my $saved, '>&', \*STDOUT or die $!;
        open STDOUT, '>:raw', $dest or die $!;
        system(@cmd) == 0 or die "@cmd failed";
        open STDOUT, '>&', $saved or die $!;
        close $saved or die $!;
    } else {
        system(@cmd) == 0 or die "@cmd failed";
    }
    return clock_gettime(CLOCK_MONOTONIC) - $start;
}

print "corpus,codec,input_bytes,encoded_bytes,runs,encode_mib_s,decode_mib_s\n";
for my $set (@sets) {
    my ($name, @files) = @$set;
    my $plain = "$dir/plain";
    open my $out, '>:raw', $plain or die $!;
    for my $file (@files) {
        open my $in, '<:raw', $file or die "$file: $!";
        local $/;
        print {$out} scalar <$in> or die $!;
        close $in or die $!;
    }
    close $out or die $!;
    my $size = -s $plain;
    die "input must be 1 byte to 256 MiB\n" unless $size && $size <= 268435456;
    my $mib = $size / 1048576;
    my $packed = "$dir/encoded";
    my $back = "$dir/recovered";
    my @methods = (
        ['ada_xz', [$tool, '--xz-encode', $plain, $packed, 3], [$tool, '--xz-decode', $packed, $back, $size]],
        ['xz', ['xz', '-T1', '-3', '-c', $plain], ['xz', '-T1', '-dc', $packed]],
        ['ada_zstd', [$zstd, 'level', $plain, $packed, 3], [$zstd, 'decode', $packed, $back]],
        ['zstd', ['zstd', '--single-thread', '-q', '-3', '-c', $plain], ['zstd', '-qdc', $packed]]
    );
    if (exists $ENV{XZ_BENCH_LEVEL} && !defined $baseline) {
        splice @methods, 2;
        $methods[0][1][-1] = $level;
        $methods[1][1][2] = "-$level";
        $_->[0] .= "_$level" for @methods;
    }
    my $reference = "$dir/reference.xz";
    if (defined $baseline) {
        timed($reference, $baseline, '--xz-encode', $plain, $reference, $level);
        timed($back, 'xz', '-T1', '-dc', $reference);
        die "reference cross-decode failed" if compare($plain, $back);
        unlink $back or die $!;
        @methods = map {
            [$_->[0], [$_->[1], '--xz-encode', $plain, $packed, $level],
             [$_->[1], '--xz-decode', $reference, $back, $size]]
        } (["baseline_xz_$level", $baseline], ["ada_xz_$level", $tool]);
    }
    my (%encode, %decode, %bytes);
    for my $run (1 .. $runs) {
        for my $i ($run % 2 ? (0 .. $#methods) : (reverse 0 .. $#methods)) {
            my ($label, $enc, $dec) = @{$methods[$i]};
            push @{$encode{$label}}, $mib / timed($packed, @$enc);
            $bytes{$label} = -s $packed;
            die "$label changed the encoded bytes" if defined $baseline && compare($packed, $reference);
            push @{$decode{$label}}, $mib / timed($back, @$dec);
            die "$label round trip failed" if compare($plain, $back);
            unlink $back or die $!;
            if (!defined $baseline && $run == 1) {
                timed($back, @{$methods[$i ^ 1][2]});
                die "$label cross-decode failed" if compare($plain, $back);
                unlink $back or die $!;
            }
            unlink $packed or die $!;
        }
    }
    unlink $reference or die $! if defined $baseline;
    for my $method (@methods) {
        my $label = $method->[0];
        my @rates = map { (sort { $a <=> $b } @$_)[int($runs / 2)] } ($encode{$label}, $decode{$label});
        printf "%s,%s,%d,%d,%d,%.3f,%.3f\n", $name, $label, $size, $bytes{$label}, $runs, @rates;
    }
}
