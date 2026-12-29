#!/usr/bin/env perl
use strict;
use warnings;
# Each case has an instrumented memory run followed by three timing runs.
sub read_matrix {
    my ($path) = @_;
    open my $fh, '<', $path or die "$path $!";
    my %cases;
    <$fh>;
    while (<$fh>) {
        s/\s//g;
        my ($codec,$corpus,$width,$bytes,$action,$status,$packed,$enc,$dec,
            undef,undef,undef,undef,undef,$peak,$live) = split /,/;
        die "invalid observation $." unless defined $live && !$live && $status eq 'OK' && $bytes && $packed;
        my $key = join ',', $codec,$corpus,$width,$bytes;
        my $c = $cases{$key} //= { size => $packed, ratio => $packed / $bytes };
        die "inconsistent output length $key" unless $c->{size} == $packed;
        if ($action eq 'audit') {
            die "duplicate audit $key" if exists $c->{peak};
            $c->{peak} = $peak;
        } elsif ($action eq 'time') {
            push @{$c->{encode}}, $bytes / (1048576 * $enc);
            push @{$c->{decode}}, $bytes / (1048576 * $dec);
        } else {
            die "unexpected mode $action";
        }
    }
    for my $key (keys %cases) {
        my $c = $cases{$key};
        die "missing audit $key" unless $c->{peak};
        for my $op (qw(encode decode)) {
            my @runs = sort {$a <=> $b} @{$c->{$op}};
            die "missing timing $key" unless @runs == 3;
            $c->{$op} = \@runs;
        }
    }
    return \%cases;
}
my $after = read_matrix(shift // die "supply matrix CSV and optional baseline CSV");
my $before = @ARGV ? read_matrix(shift) : {};
my %wins;
my $common = 0;
print "codec,corpus,workers,bytes,encoded,ratio,peak_encode_heap";
for my $op (qw(encode decode)) {
    print ",${op}_min,${op}_median,${op}_max,${op}_baseline_median";
}
print "\n";
for my $key (sort keys %$after) {
    my $c = $after->{$key};
    my $old = $before->{$key};
    $common++ if $old;
    printf "%s,%d,%.6f,%d", $key, $c->{size}, $c->{ratio}, $c->{peak};
    for my $op (qw(encode decode)) {
        printf ",%.3f,%.3f,%.3f", @{$c->{$op}};
        print $old ? sprintf(",%.3f",$old->{$op}[1]) : ",new";
        $wins{$op}++ if $old && $c->{$op}[1] > $old->{$op}[1];
    }
    print "\n";
}
for my $op (qw(encode decode)) {
    printf STDERR "%s faster %d/%d\n", $op, $wins{$op} // 0, $common;
}
