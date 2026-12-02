#!/usr/bin/env perl
# _research_matrix.pl — the enumeration coverage matrix for a study parent directory.
# Lives outside any sealed research run (docs/.local/research-matrix/), so several
# child runs can fill one object×dimension grid. Cells hold a confirmed claim ref
# (run_id/cNN) or "-".
#
# usage:
#   _research_matrix.pl init  <parent> <objects-csv> <dims-csv>
#   _research_matrix.pl bind  <parent> <object> <dim> <run_id/cNN>
#   _research_matrix.pl check <parent>
#   _research_matrix.pl show  <parent>
# exit: 0 ok | 1 refused / matrix gate | 2 usage | 3 MATRIX GATE (empty cells)
use strict;
use warnings;
use File::Path qw(make_path);

my $sub = shift @ARGV // '';
my $parent = shift @ARGV // '';
die "usage: _research_matrix.pl init|bind|check|show <parent> …\n" unless length $parent && $sub =~ /^(?:init|bind|check|show)$/;

sub mdir { "$parent/docs/.local/research-matrix" }
sub spec_path { mdir() . "/spec.tsv" }
sub cells_path { mdir() . "/cells.tsv" }

sub clean {
    my $s = shift // '';
    $s =~ s/\A\s+|\s+\z//g;
    $s =~ s/\t/ /g;
    $s;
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
    open my $h, '<:encoding(UTF-8)', spec_path() or die "no matrix in $parent (research_ctl.sh matrix init first)\n";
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
    open my $h, '<:encoding(UTF-8)', $p or die "cannot read $p: $!\n";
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
    open my $h, '>:encoding(UTF-8)', $tmp or die "cannot write $tmp: $!\n";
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
    open my $h, '>:encoding(UTF-8)', $stmp or die "cannot write spec: $!\n";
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

if ($sub eq 'check' || $sub eq 'show') {
    my ($objs, $dims) = read_spec();
    my $cell = read_cells();
    my @missing;
    my $filled = 0;
    for my $o (@$objs) {
        for my $d (@$dims) {
            my $k = "$o\t$d";
            my $r = $cell->{$k} // '-';
            if ($r eq '-' || $r eq '') {
                push @missing, "$o\t$d";
            } else {
                $filled++;
            }
            print "$o\t$d\t$r\n" if $sub eq 'show';
        }
    }
    my $total = @$objs * @$dims;
    if ($sub eq 'show') {
        print "filled\t$filled\ttotal\t$total\tmissing\t" . scalar(@missing) . "\n";
        exit 0;
    }
    if (@missing) {
        print "gate\t" . scalar(@missing) . "\t$total\n";
        print "$_\n" for @missing;
        exit 3;
    }
    print "MATRIX OK: $filled/$total cells bound\n";
    exit 0;
}

die "unknown subcommand\n";
