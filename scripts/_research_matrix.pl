#!/usr/bin/env perl
# _research_matrix.pl — the enumeration coverage matrix for a study parent directory.
# Lives outside any sealed research run (docs/.local/research-matrix/), so several
# child runs can fill one object×dimension grid. Cells hold a confirmed claim ref
# (run_id/cNN) or "-".
#
# usage:
#   _research_matrix.pl init   <parent> <objects-csv> <dims-csv>
#   _research_matrix.pl bind   <parent> <object> <dim> <run_id/cNN>
#   _research_matrix.pl absent <parent> <object> <dim> <reason>
#   _research_matrix.pl check  <parent>
#   _research_matrix.pl show   <parent>
# exit: 0 ok | 1 refused | 2 usage | 3 MATRIX GATE (empty cells)
# check prints every bound reference as "ref<TAB><object><TAB><dimension><TAB><reference>": the cells live
# outside the seal, so the caller (research_ctl.sh matrix check) resolves each of them against a confirmed
# claim before it calls the gate met. This script knows the shape of a reference, never whether it exists.
# Every file is read and written as bytes: the arguments are already UTF-8 on the command line, and an encoding
# layer on top of that would write every CJK name twice-encoded (éªé... instead of 阿里云).
# A cell is "-' (empty, fails check), "r…/cNN" (bound), or "absent:<reason>" (explicitly no document for that
# dimension — passes check, reason must be ≥4 non-space chars). Do not stretch a near-match clause into a cell
# that the object does not have; mark it absent instead.
use strict;
use warnings;
use File::Path qw(make_path);

my $sub = shift @ARGV // '';
my $parent = shift @ARGV // '';
die "usage: _research_matrix.pl init|bind|absent|check|show <parent> …\n" unless length $parent && $sub =~ /^(?:init|bind|absent|check|show)$/;

sub mdir { "$parent/docs/.local/research-matrix" }
sub spec_path { mdir() . "/spec.tsv" }
sub cells_path { mdir() . "/cells.tsv" }

sub clean { # a tab, CR or newline in a value would split the row or forge one: all become one space
    # the same rule as the ledger's clean (scripts/_research_ledger.pl, sub clean): a value that reaches a row
    # of a TSV must not be able to break it. The two must not drift: a cell is written here and read back by
    # these same rules, and a reason with a newline in it would split the cells file and brick the gate
    my $s = shift // '';
    $s =~ s/[\t\r\n]+/ /g;
    $s =~ s/\A\s+|\s+\z//g;
    $s;
}

sub is_ref { # the shape of a reference, not the proof: a cell may name a run that never existed, so the
    # caller resolves every reference (research_ctl.sh matrix check) before the gate is met
    my $r = shift // '';
    $r =~ /\Ar[0-9a-f]{16}\/c[0-9]{2,}\z/;
}
sub is_absent {
    my $r = shift // '';
    $r =~ /\Aabsent:.+/;
}
sub absent_reason {
    my $r = shift // '';
    return '' unless $r =~ /\Aabsent:(.*)\z/s;
    return clean($1);
}
sub cell_state { # value -> empty|bound|absent|bad
    my $r = shift // '';
    return 'empty' if $r eq '' || $r eq '-';
    return 'bound' if is_ref($r);
    return 'absent' if is_absent($r) && length(absent_reason($r)) >= 4;
    return 'bad';
}

sub split_csv {
    my $raw = shift;
    my @out;
    for my $p (split /,/, $raw) {
        my $x = clean($p);
        next unless length $x;
        die "a name must not contain a comma or tab: \"$x\"\n" if $x =~ /[,\t]/;
        push @out, $x;
    }
    @out;
}

sub read_spec {
    my (%obj, %dim, @objs, @dims);
    open my $h, '<', spec_path() or die "no matrix in $parent (research_ctl.sh matrix init first)\n";
    while (my $l = <$h>) {
        chomp $l;
        next if $l =~ /\A\s*(?:#|$)/;
        my ($k, $v) = split /\t/, $l, 2;
        die "bad spec line: $l\n" unless defined $v && ($k eq 'object' || $k eq 'dimension');
        $v = clean($v);
        if ($k eq 'object') {
            die "duplicate object in spec: $v\n" if $obj{$v}++;
            push @objs, $v;
        } else {
            die "duplicate dimension in spec: $v\n" if $dim{$v}++;
            push @dims, $v;
        }
    }
    close $h;
    die "matrix spec has no objects\n" unless @objs;
    die "matrix spec has no dimensions\n" unless @dims;
    (\@objs, \@dims);
}

sub read_cells {
    my %cell;
    my $p = cells_path();
    return \%cell unless -f $p;
    open my $h, '<', $p or die "cannot read $p: $!\n";
    while (my $l = <$h>) {
        chomp $l;
        next if $l =~ /\A\s*(?:#|$)/;
        my ($o, $d, $r) = split /\t/, $l, 3;
        die "bad cell line: $l\n" unless defined $o && defined $d && defined $r;
        $cell{clean($o) . "\t" . clean($d)} = clean($r);
    }
    close $h;
    \%cell;
}

sub write_cells {
    my ($objs, $dims, $cell) = @_;
    make_path(mdir());
    my $tmp = cells_path() . ".tmp.$$";
    open my $h, '>', $tmp or die "cannot write $tmp: $!\n";
    for my $o (@$objs) {
        for my $d (@$dims) {
            my $k = "$o\t$d";
            my $r = exists $cell->{$k} ? $cell->{$k} : '-';
            print {$h} "$o\t$d\t$r\n" or die "cannot write cell: $!\n";
        }
    }
    close $h or die "cannot close cells: $!\n";
    rename $tmp, cells_path() or die "cannot publish cells: $!\n";
}

if ($sub eq 'init') {
    my ($ocsv, $dcsv) = @ARGV;
    die "usage: _research_matrix.pl init <parent> <objects-csv> <dims-csv>\n" unless defined $ocsv && defined $dcsv;
    die "a matrix already exists in " . mdir() . "\n" if -e spec_path() || -e cells_path();
    my @objs = split_csv($ocsv);
    my @dims = split_csv($dcsv);
    die "need at least one object\n" unless @objs;
    die "need at least one dimension\n" unless @dims;
    my %seen;
    for (@objs, @dims) { die "duplicate name in init: $_\n" if $seen{$_}++ }
    make_path(mdir());
    my $stmp = spec_path() . ".tmp.$$";
    open my $h, '>', $stmp or die "cannot write spec: $!\n";
    print {$h} "object\t$_\n" for @objs;
    print {$h} "dimension\t$_\n" for @dims;
    close $h or die "cannot close spec: $!\n";
    rename $stmp, spec_path() or die "cannot publish spec: $!\n";
    my %cell;
    for my $o (@objs) { for my $d (@dims) { $cell{"$o\t$d"} = '-' } }
    write_cells(\@objs, \@dims, \%cell);
    print "MATRIX " . scalar(@objs) . " objects × " . scalar(@dims) . " dimensions = " . (scalar(@objs) * scalar(@dims)) . " cells (all empty)\n";
    exit 0;
}

if ($sub eq 'bind') {
    my ($obj, $dim, $ref) = @ARGV;
    die "usage: _research_matrix.pl bind <parent> <object> <dim> <run_id/cNN>\n" unless defined $obj && defined $dim && defined $ref;
    $obj = clean($obj); $dim = clean($dim); $ref = clean($ref);
    die "claim ref must look like r<16 hex>/c<nn>\n" unless $ref =~ /\Ar[0-9a-f]{16}\/c[0-9]{2,}\z/;
    my ($objs, $dims) = read_spec();
    my %ok_o = map { $_ => 1 } @$objs;
    my %ok_d = map { $_ => 1 } @$dims;
    die "object \"$obj\" is not in the matrix spec\n" unless $ok_o{$obj};
    die "dimension \"$dim\" is not in the matrix spec\n" unless $ok_d{$dim};
    my $cell = read_cells();
    my $k = "$obj\t$dim";
    $cell->{$k} = $ref;
    write_cells($objs, $dims, $cell);
    print "BOUND $obj × $dim -> $ref\n";
    exit 0;
}

if ($sub eq 'absent') {
    my ($obj, $dim, $reason) = @ARGV;
    die "usage: _research_matrix.pl absent <parent> <object> <dim> <reason>\n" unless defined $obj && defined $dim && defined $reason;
    # a newline in the reason would split the cell row and leave a line the gate can never read back: the reason
    # is refused before it is written, and clean would fold a newline into a space anyway
    die "absent reason must be one line: a newline in it would split the cells file and break the gate for good\n"
        if $reason =~ /[\r\n]/;
    $obj = clean($obj); $dim = clean($dim); $reason = clean($reason);
    die "absent needs a reason of at least 4 non-space characters (why this object has no document for that dimension)\n"
        unless $reason =~ /\S{4,}/;
    die "absent reason must not look like a claim ref\n" if is_ref($reason);
    die "absent reason must not itself start with absent:\n" if $reason =~ /\Aabsent:/;
    my ($objs, $dims) = read_spec();
    my %ok_o = map { $_ => 1 } @$objs;
    my %ok_d = map { $_ => 1 } @$dims;
    die "object \"$obj\" is not in the matrix spec\n" unless $ok_o{$obj};
    die "dimension \"$dim\" is not in the matrix spec\n" unless $ok_d{$dim};
    my $cell = read_cells();
    my $k = "$obj\t$dim";
    $cell->{$k} = "absent:$reason";
    write_cells($objs, $dims, $cell);
    print "ABSENT $obj × $dim — $reason\n";
    exit 0;
}

if ($sub eq 'check' || $sub eq 'show') {
    my ($objs, $dims) = read_spec();
    my $cell = read_cells();
    my (@missing, @bad, @refs);
    my ($bound, $absent) = (0, 0);
    for my $o (@$objs) {
        for my $d (@$dims) {
            my $k = "$o\t$d";
            my $r = $cell->{$k} // '-';
            my $st = cell_state($r);
            if ($st eq 'empty') { push @missing, "$o\t$d"; }
            elsif ($st eq 'bound') { $bound++; push @refs, "$o\t$d\t$r"; }
            elsif ($st eq 'absent') { $absent++; }
            else { push @bad, "$o\t$d\t$r"; }
            print "$o\t$d\t$r\n" if $sub eq 'show';
        }
    }
    my $total = @$objs * @$dims;
    if ($sub eq 'show') {
        print "bound\t$bound\tabsent\t$absent\ttotal\t$total\tmissing\t" . scalar(@missing) . "\n";
        exit 0;
    }
    if (@bad) {
        print "bad\t" . scalar(@bad) . "\n";
        print "$_\n" for @bad;
        exit 1;
    }
    if (@missing) {
        print "gate\t" . scalar(@missing) . "\t$total\tbound\t$bound\tabsent\t$absent\n";
        print "$_\n" for @missing;
        exit 3;
    }
    print "MATRIX OK: $total/$total cells settled ($bound bound, $absent absent)\n";
    # the bound references, for the caller to resolve: the cells are outside the seal, so the gate is met only
    # when every one of them names a confirmed claim (research_ctl.sh reads these lines and looks each one up)
    print "ref\t$_\n" for @refs;
    exit 0;
}

die "unknown subcommand\n";
