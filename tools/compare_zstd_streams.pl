# Alternate two zlib_bench_zstd builds and compare verified round trips or decoding of a supplied frame.
use strict;
use warnings;
use Scalar::Util qw(looks_like_number);

my $decode = @ARGV && $ARGV[0] eq '--decode';
shift @ARGV if $decode;
die "usage: perl tools/compare_zstd_streams.pl OLD NEW FILE LEVEL CHUNK [ITERATIONS]\n"
  . "       perl tools/compare_zstd_streams.pl --decode OLD NEW FILE FRAME CHUNK [ITERATIONS]\n"
    unless @ARGV == 5 || @ARGV == 6;
my ($old, $new, $file, $source, $chunk, $iterations) = @ARGV;
$iterations //= 1;
my $pairs = $ENV{ZSTD_BENCH_RUNS} // 5;
my $window = $ENV{ZSTD_WINDOW_LOG} //= ($decode ? 23 : 17);
die "ZSTD_BENCH_RUNS must be a positive odd integer\n" unless $pairs =~ /\A[1-9][0-9]*\z/ && $pairs % 2;
die "ZSTD_WINDOW_LOG must be 17 through 23\n" unless $window =~ /\A(?:1[7-9]|2[0-3])\z/;
die "expected a nonempty corpus file\n" unless $file ne '-' && -f $file && -s $file;
if ($decode) {
    die "expected a nonempty compressed file\n" unless -f $source && -s $source;
} else {
    die "level must be an integer from -131072 through 22\n"
        unless $source =~ /\A-?[0-9]+\z/ && $source >= -131072 && $source <= 22;
}
die "chunk and iterations must be positive integers\n"
    unless $chunk =~ /\A[1-9][0-9]*\z/ && $iterations =~ /\A[1-9][0-9]*\z/;

my @models = qw(CALLBACKS WORKSPACE FILTER);
my @builds = ($old, $new);
my $size = -s $file;
my $frame_bytes = $decode ? -s $source : undef;
my @fields = $decode ? ('decode') : ('encode', 'decode');
my $expected = $decode
    ? 'model,input_bytes,compressed_bytes,chunk_bytes,runs,decode_MiB_s,window_log'
    : 'pattern,level,input_bytes,compressed_bytes,ratio_percent,encode_MiB_s,decode_MiB_s,model,chunk_bytes,window_log';
my (@sizes, @rates);
sub collect {
    my ($slot) = @_;
    my $exe = $builds[$slot];
    open my $csv, '-|', $exe, ($decode ? 'decode' : $size), $iterations, $chunk, $file, $source or die "$exe: $!\n";
    my $header = <$csv> // '';
    chomp $header;
    die "$exe: unexpected streaming benchmark columns\n" unless $header eq $expected;
    my %seen;
    while (my $line = <$csv>) {
        chomp $line;
        my @row = split /,/, $line, -1;
        s/^\s+|\s+$//g for @row;
        my ($model, $input, $bytes, $block, $log, @values);
        if ($decode) {
            die "$exe: invalid decode row\n" unless @row == 7 && !grep { !looks_like_number($_) } @row[1..6];
            die "$exe: wrong frame size or iteration count\n" unless $row[2] == $frame_bytes && $row[4] == $iterations;
            ($model, $input, $bytes, $block, $log, @values) = @row[0,1,2,3,6,5];
        } else {
            die "$exe: invalid benchmark row\n"
                unless @row == 10 && $row[0] eq 'FILE' && !grep { !looks_like_number($_) } @row[1..3,5,6,8,9];
            die "$exe: wrong level\n" unless $row[1] == $source;
            ($model, $input, $bytes, $block, $log, @values) = @row[7,2,3,8,9,5,6];
        }
        die "$exe: mismatched benchmark settings or duplicate $model\n"
            unless $model =~ /\A(?:CALLBACKS|WORKSPACE|FILTER)\z/ && !$seen{$model}++
                && $input == $size && $block == $chunk && $log == $window;
        $sizes[$slot]{$model} //= $bytes;
        die "$exe: unstable $model frame size\n" unless $bytes > 0 && $sizes[$slot]{$model} == $bytes;
        for my $field (@fields) {
            my $value = shift @values;
            die "$exe: invalid $model rate\n" unless $value > 0;
            push @{$rates[$slot]{$model}{$field}}, $value;
        }
    }
    close $csv or die "$exe: streaming benchmark failed\n";
    die "$exe: missing streaming model\n" unless keys(%seen) == @models;
}

for my $pair (1 .. $pairs) {
    collect($_) for ($pair % 2 ? (0, 1) : (1, 0));
}

sub median {
    my @sorted = sort { $a <=> $b } @_;
    return $sorted[int(@sorted / 2)];
}

print "model,", ($decode ? "" : "level,"), "window_log,chunk_bytes,pairs,iterations,",
      ($decode ? "compressed_bytes," : "old_bytes,new_bytes,old_encode_MiB_s,new_encode_MiB_s,encode_ratio,"),
      "old_decode_MiB_s,new_decode_MiB_s,decode_ratio\n";
for my $model (@models) {
    my @values = ($model);
    push @values, $source unless $decode;
    push @values, $window, $chunk, $pairs, $iterations, $sizes[0]{$model};
    push @values, $sizes[1]{$model} unless $decode;
    for my $field (@fields) {
        my ($before, $after) = map { $_->{$model}{$field} } @rates;
        my @ratios = map { $after->[$_] / $before->[$_] } 0 .. $pairs - 1;
        push @values, sprintf('%.2f', median(@$before)), sprintf('%.2f', median(@$after)),
                      sprintf('%.4f', median(@ratios));
    }
    print join(',', @values), "\n";
}
