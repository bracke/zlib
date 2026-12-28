# Compare two release zstd_file binaries with stock on identical concatenated frames.
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(basename);
use File::Compare qw(compare);
use File::Temp qw(tempdir);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

die "usage: perl tools/compare_zstd_decode.pl OLD NEW INPUT ...\n" unless @ARGV >= 3;
my ($old, $new, @inputs) = @ARGV;
my $level = $ENV{ZSTD_FRAME_LEVEL} // 10;
die "ZSTD_FRAME_LEVEL must be an integer from 1 through 22\n" unless $level =~ /\A(?:[1-9]|1[0-9]|2[0-2])\z/;
my @level_args = ($level > 19 ? ('--ultra') : (), "-$level");
for ($old, $new) {
    die "missing executable: $_\n" unless -f && -x;
    $_ = abs_path($_);
}

sub repeat_file {
    my ($path, $data, $copies) = @_;
    open my $dest, '>:raw', $path or die "$path: $!";
    print {$dest} $data x $copies or die "$path: $!";
    close $dest or die "$path: $!";
}

my $dir = tempdir(CLEANUP => 1);
my ($source, $frame, $expected, $out) = map { "$dir/$_" } qw(source input.zst expected out);
my @commands = (
    [$old, 'decode', $frame, $out],
    [$new, 'decode', $frame, $out],
    ['zstd', '-qd', '--single-thread', $frame, '-o', $out],
);
$| = 1;
print "input,frames,decoded_bytes,old_MiB_s,new_MiB_s,stock_MiB_s\n";
for my $path (@inputs) {
    die "missing or empty input: $path\n" unless -f $path && -s _;
    open my $file, '<:raw', $path or die "$path: $!";
    my $length = read $file, my $plain, 12 * 1048576;
    die "cannot read $path\n" unless $length;
    close $file or die "$path: $!";
    repeat_file($source, $plain, 1);
    open my $encoder, '-|', 'zstd', '-qc', '--single-thread', '--zstd=wlog=22', @level_args, $source or die $!;
    my $encoded = do { local $/; <$encoder> };
    close $encoder or die "stock compression failed for $path\n";
    # Bound the number of frames for tiny inputs.
    my $copies = int(48 * 1048576 / $length);
    $copies = 1024 if $copies > 1024;
    repeat_file($frame, $encoded, $copies);
    repeat_file($expected, $plain, $copies);
    my $bytes = $length * $copies;
    my @rates;
    for my $run (0 .. 4) {
        for my $i (0 .. 2) {
            my $slot = ($run + $i) % 3;
            my $start = clock_gettime(CLOCK_MONOTONIC);
            system @{$commands[$slot]} and die "decode failed for $path with $commands[$slot][0]\n";
            my $elapsed = clock_gettime(CLOCK_MONOTONIC) - $start;
            push @{$rates[$slot]}, $bytes / 1048576 / $elapsed;
            die "incorrect output for $path with $commands[$slot][0]\n"
                if -s $out != $bytes || (!$run && compare($expected, $out));
            unlink $out or die "$out: $!";
        }
    }
    my @median = map { (sort { $a <=> $b } @$_)[2] } @rates;
    my $name = basename($path);
    $name =~ s/"/""/g;
    printf qq{"%s",%d,%d,%.4f,%.4f,%.4f\n}, $name, $copies, $bytes, @median;
}
