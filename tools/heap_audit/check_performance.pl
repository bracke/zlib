#!/usr/bin/env perl
use strict;
use warnings;
# Compare paired observations on the same host. A direction fails if its
# median across cases loses >15%, or a stable case loses >30%.
my ($path) = @ARGV;
open my $fh, '<', $path or die "supply a paired summary CSV\n";
my $header = <$fh>;
my (%seen, %ratios);
my $failed = 0;
while (<$fh>) {
    chomp;
    my @v = split /,/;
    my $key = join ',', @v[0..3];
    die "malformed observation $key\n" unless @v == 15 && !$seen{$key}++;
    for my $i (7,11) {
        my ($min,$median,$max,$baseline) = @v[$i..$i+3];
        die "invalid timing $key\n" unless $min > 0 && $max >= $median && $median >= $min;
        next if $baseline eq 'new' && $v[0] eq 'ALONE';
        die "missing baseline $key\n" unless $baseline > 0;
        my $op = $i == 7 ? 'encode' : 'decode';
        my $ratio = $median / $baseline;
        push @{$ratios{$op}}, $ratio;
        if ($ratio < 0.70 && $max / $min <= 1.10) {
            warn "$op slowdown $key, ratio $ratio\n";
            $failed = 1;
        }
    }
}
die "expected 56 measurements\n" unless keys(%seen) == 56;
for my $op (qw(encode decode)) {
    my @r = sort {$a <=> $b} @{$ratios{$op}};
    die "expected 52 comparisons\n" unless @r == 52;
    my $median = ($r[25] + $r[26]) / 2;
    printf "%s median throughput ratio %.3f\n", $op, $median;
    $failed = 1 if $median < 0.85;
}
exit $failed;
