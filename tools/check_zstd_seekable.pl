# Independent little-endian seek-table reader and writer for CLI differential tests.
use strict;
use warnings;
use File::Compare qw(compare);
use File::Spec;
my ($work, $tool) = @ARGV;
$tool = File::Spec->rel2abs($tool);
chdir $work or die $!;
sub load {
    open my $in, '<:raw', $_[0] or die "$_[0] $!";
    local $/;
    return scalar <$in>;
}
sub save {
    open my $out, '>:raw', $_[0] or die $!;
    print {$out} $_[1] or die $!;
    close $out or die $!;
}
sub run {
    system @_ and die "@_ failed";
}
my $plain = load('plain');
my $wire = '';
my $entries = '';
my $count = 0;
for (my $start = 0; $start < length $plain; $start += 65537) {
    my $part = substr($plain, $start, 65537);
    save('piece', $part);
    run('zstd', '-qf', 'piece', '-o', 'piece.zst');
    my $frame = load('piece.zst');
    $wire .= $frame;
    $entries .= pack('VV', length($frame), length($part));
    ++$count;
}
my $table = $entries . pack('VCV', $count, 0, 0x8f92eab1);
save('independent.zst', $wire . pack('VV', 0x184d2a5e, length($table)) . $table);
run($tool, 'range', 'independent.zst', 'slice', 65535, 65541);
die "range mismatch" unless load('slice') eq substr($plain, 65535, 65541);
run($tool, 'parallel', 'independent.zst', 'parallel.out');
die "parallel mismatch" if compare('plain', 'parallel.out');

# Correct totals cannot make multiple frames into one seek entry.
die "need multiple frames" unless $count > 1;
save('merged.zst', $wire . pack('VVVVVCV', 0x184d2a5e, 17, length($wire), length($plain), 1, 0, 0x8f92eab1));
my $result = system $tool, 'range', 'merged.zst', 'bad-slice', 0, 1;
die "merged entry accepted or tool failed" unless $result == 256;

# In the reverse direction, walk entries independent of Ada and extract
# each complete frame using the stock decoder. The low hash word in the
# table must equal the frame trailer verified by the stock decoder.
run($tool, 'seekable', 'plain', 'indexed.zst');
$wire = load('indexed.zst');
my ($n, $flags, $footer) = unpack('VCV', substr($wire, -9));
die "bad footer" unless $flags == 128 && $footer == 0x8f92eab1 && $n >= 2;
my $at = length($wire) - 17 - 12 * $n;
my ($magic, $size) = unpack('VV', substr($wire, $at, 8));
die "bad table" unless $magic == 0x184d2a5e && $size == 9 + 12 * $n;
my ($offset, $seen) = (0, 0);
for my $i (0 .. $n - 1) {
    my ($packed, $decoded, $check) = unpack('VVV', substr($wire, $at + 8 + 12 * $i, 12));
    my $frame = substr($wire, $offset, $packed);
    die "bad entry" unless unpack('V', substr($frame, -4)) == $check;
    save('one.zst', $frame);
    run('zstd', '-qdf', 'one.zst', '-o', 'one.out');
    die "bad frame" unless load('one.out') eq substr($plain, $seen, $decoded);
    $offset += $packed;
    $seen += $decoded;
}
die "bad totals" unless $offset == $at && $seen == length($plain);
