#!/usr/bin/perl
# _research_ledger.pl — the ledger of a research run and every rule decided from it. One subcommand per question
# the driver or a gate asks; TSV or a verdict on stdout. research_ctl.sh owns argument checks and messages.
#   norm_url                    stdin: URLs, one per line -> each one's dedup key
#   (the other subcommands are appended below, one block each)
use strict; use warnings;
use Digest::MD5;
use Digest::SHA;
use File::Temp ();
use File::Basename ();
use Cwd ();
use Encode ();

my $VOTES = 3; my $KILL = 2; my $AGREE = 2; my $MAX_FETCH = 15; my $MAX_CLAIMS = 25; my $MAX_ANGLES = 6;
my ($B, $A, $S, $F, $C, $V, $P, $PROFILE); # the run a subcommand works on, loaded by load_ledger
my %ON_LIST; # claim id => 1 for the claims on the verify list
my %REL = (high => 0, medium => 1, low => 2);
my %QUAL = (primary => 0, secondary => 1, blog => 2, forum => 3, unreliable => 4, failed => 4);
my %IMP = (central => 0, clause => 1, supporting => 2, tangential => 3);
# A clause of a local source is confirmed by its quote alone: nobody votes on it, so the quote has to carry its own
# context. A local file may be a one-line stub (http needs 300 characters of page), hence the floor on the quote itself.
# Characters, not bytes (char_len). An http page keeps its old rule: a single short sentence there may still be a clause.
my $LOCAL_CLAUSE_MIN_QUOTE = 40;

my $sub = shift or die "usage: _research_ledger.pl <subcommand> …\n";

sub norm_url { # stdin: one locator per line -> each one's dedup key (a line that is no locator keeps its old key)
    chomp(my @u = <STDIN>);
    for (@u) { my $k = eval { loc_key(loc_parts($_)) }; print((defined $k ? $k : norm_one($_)) . "\n") }
    exit 0;
}

# ---- locators: a source is an http(s) page (unchanged), or a local one — a file of a repository at a pinned commit, a
# file on disk, or an mcp tool call whose page is the snapshot taken for it. The locator sits in the column the URL used
# to sit in; a trailing #L<start>-L<end> tells a reader where the quote sits and is never part of the dedup key.
my $LINE_HINT = qr/#L\d+(?:-L\d+)?\z/;
# the path of a repo source is normalised before it names anything: one file must not be two sources (two budget
# slots, two sets of claims) because it was written two ways. A path that climbs above the repository root names a
# file that is not in the repository, and is refused
sub norm_repo_path { # a path inside a repository -> the same path with its . and .. segments resolved
    my $p = shift;
    my @out;
    for my $seg (split m{/+}, $p) {
        next if $seg eq '' || $seg eq '.';
        if ($seg eq '..') {
            die "a repo source must name a path inside the repository (repo:<abs path>@<commit>:<file>): the path climbs above the repository root\n"
                unless @out;
            pop @out;
            next;
        }
        push @out, $seg;
    }
    join('/', @out)
}
sub loc_parts { # locator -> { kind => http|repo|file|mcp, … }; a locator that is none of them is refused as before
    my $u = shift; $u =~ s/^\s+|\s+$//g;
    my ($hint) = $u =~ m{($LINE_HINT)}; # the line range stays in the locator: it tells a reader where the quote sits
    my $bare = $u; $bare =~ s/$LINE_HINT//;
    if ($bare =~ m{^repo:(.*)$}s) {
        my ($repo, $commit, $path) = $1 =~ m{^(.*)@([0-9a-fA-F]{7,40}):(.+)$}s;
        die "a repo source must pin a commit (repo:<path>@<commit>:<file>)\n" unless defined $path;
        die "a repo source must name an absolute repository path (repo:<abs path>@<commit>:<file>)\n" unless $repo =~ m{^/};
        return { kind => 'repo', repo => $repo, commit => lc $commit, path => norm_repo_path($path), hint => $hint // '' };
    }
    if ($bare =~ m{^file:(.*)$}s) {
        my $path = $1;
        die "a file source must name an absolute path (file:<abs path>)\n" unless $path =~ m{^/};
        return { kind => 'file', path => $path };
    }
    if ($bare =~ m{^mcp:(.*)$}s) {
        my ($server, $tool, $hash) = $1 =~ m{^([^\s/@]+)/([^\s/@]+)@([0-9A-Za-z._-]+)$};
        die "an mcp source must name its server, tool and arguments hash (mcp:<server>/<tool>@<args-hash>)\n"
            unless defined $hash;
        return { kind => 'mcp', server => $server, tool => $tool, hash => $hash };
    }
    die "the URL must be a full http(s) address a page can be fetched from, not a description or NONE\n"
        unless $u =~ m{^https?://[^\s/?#]+\.[^\s/?#]+\S*$}i;
    { kind => 'http', url => $u }
}
sub loc_path { # locator parts -> the path the local quality table is asked about (repo: the path inside the repository)
    my $p = shift;
    $p->{kind} eq 'repo' || $p->{kind} eq 'file' ? $p->{path} : undef
}
sub loc_key { # locator parts -> its dedup key: http as before; a local one by what it points at, never by its line hint
    my $p = shift;
    return norm_one($p->{url}) if $p->{kind} eq 'http';
    if ($p->{kind} eq 'repo') {
        my $repo = Cwd::abs_path($p->{repo}) // $p->{repo};
        # the path in the repository is normalised (its . and .. segments resolved): the key must name the file, not
        # the way it was written, or one file would be two sources and two budgets
        return "repo:$repo\@$p->{commit}:" . norm_repo_path($p->{path});
    }
    return 'file:' . (Cwd::abs_path($p->{path}) // $p->{path}) if $p->{kind} eq 'file';
    "mcp:$p->{server}/$p->{tool}/$p->{hash}"
}
# ---- the local quality table: references/local-quality.tsv (pattern<TAB>quality | deny, # comments), data and not code.
# deny covers the basename whatever the directory; a quality row covers the path (and the basename when it has no /).
sub local_table {
    my $tbl = ($ENV{RESEARCH_LOCAL_TABLE} // '') ne '' ? $ENV{RESEARCH_LOCAL_TABLE}
            : File::Basename::dirname(Cwd::abs_path($0)) . '/../references/local-quality.tsv';
    open my $th, '<', $tbl or die "the local quality table $tbl is missing: it is part of the research skill\n";
    my @rows;
    while (my $l = <$th>) {
        chomp $l; next if $l =~ /^\s*(?:#|$)/;
        my ($d, $lv) = split /\t/, $l;
        next unless defined $lv && length $d && ($lv eq 'deny' || exists $QUAL{$lv});
        push @rows, [$d, $lv];
    }
    close $th; \@rows
}
sub glob_re { # a path pattern -> the regex it stands for: **/ may stand for any number of directories, * stops at /
    my $p = shift; my $re = '';
    for my $t ($p =~ /(\*\*\/|\*\*|\*|\?|[^*?]+)/g) {
        if    ($t eq '**/') { $re .= '(?:.*/)?' }
        elsif ($t eq '**')  { $re .= '.*' }
        elsif ($t eq '*')   { $re .= '[^/]*' }
        elsif ($t eq '?')   { $re .= '[^/]' }
        else                { $re .= quotemeta $t }
    }
    qr/\A$re\z/
}
sub secret_hit { # path -> the deny pattern its basename is covered by (case-insensitive), or undef
    my $path = shift; my $b = lc File::Basename::basename($path);
    for my $r (@{ local_table() }) { next unless $r->[1] eq 'deny'; return $r->[0] if $b =~ glob_re(lc $r->[0]) }
    undef
}
sub local_ceiling { # path -> the worst quality the first pattern covering it allows, or undef when none does
    my $path = shift;
    for my $r (@{ local_table() }) {
        next if $r->[1] eq 'deny';
        my $re = glob_re($r->[0]);
        return $r->[1] if $path =~ $re || ($r->[0] !~ m{/} && File::Basename::basename($path) =~ $re);
    }
    undef
}
sub char_len { # text -> its length in characters: the ledger holds UTF-8 bytes, and a continuation byte is no character
    my $t = shift;
    my $n = length($t) - ($t =~ tr/\x80-\xBF//);
    $n > 0 ? $n : length($t)
}
norm_url() if $sub eq 'norm_url'; # after the locator helpers it uses

# ---- the ledger: TSV files under <dir>/docs/.local/research/, sealed by a digest of all their rows. A run started since
# run ids exist carries one (run.id) and seals its question with it (seal 'v2:<sha256>'); a run from before that keeps the
# seal it was given (a bare md5 of the six TSV files) and has no id: it is read, written and archived as before, only
# nothing outside it can point at one of its claims once another run has taken its place
my @FILES = qw(angles.tsv sources.tsv fetch.tsv claims.tsv votes.tsv profile.tsv);
sub base { my $d = shift; "$d/docs/.local/research" }
sub rows { # file -> [ [fields], … ]; a missing file is an empty ledger
    my $f = shift;
    open my $h, '<', $f or return [];
    my @r;
    while (my $l = <$h>) { chomp $l; next if $l eq ''; push @r, [split /\t/, $l, -1] }
    close $h; \@r
}
sub put { # file, rows -> rewritten whole (append-only in spirit: the caller passes the rows it read plus new ones)
    my ($f, $r) = @_;
    open my $h, '>', $f or die "cannot write $f: $!\n";
    print $h join("\t", @$_), "\n" for @$r;
    close $h;
}
my @SEALED = (@FILES, 'run.id', 'question.txt');
sub digest { # ledger path, seal version (1 | 2) -> what its files add up to; '' when a file the version seals is missing
    my ($b, $v) = @_;
    my $m = $v == 2 ? Digest::SHA->new(256) : Digest::MD5->new;
    my @list = $v == 2 ? @SEALED : @FILES;
    for my $f (@list) {
        open my $h, '<', "$b/$f" or do { return '' if $v == 2; next };
        $m->add("[$f]");
        if ($v == 2) { binmode $h; my $t = do { local $/; <$h> // '' }; $m->add(length($t) . ':', $t) }
        else { while (my $l = <$h>) { $m->add($l) } }
        close $h;
    }
    ($v == 2 ? 'v2:' : '') . $m->hexdigest
}
sub key_of { # ledger path -> the seal recorded in it, or ''
    my $b = shift;
    open my $h, '<', "$b/.key" or return '';
    chomp(my $k = <$h> // ''); close $h; $k
}
sub run_id { # ledger path -> its id, '' for a run without one; the seal says whether the file may be trusted
    my $t = slurp("$_[0]/run.id");
    $t =~ /\A(r[0-9a-f]{16})\n\z/ ? $1 : ''
}
sub new_run_id { # backup directory -> an id no archived run there carries (16 hex digits)
    my $backup = shift; my $id;
    for (1 .. 20) {
        my $buf = '';
        if (open my $u, '<:raw', '/dev/urandom') { read($u, $buf, 8); close $u }
        $id = 'r' . unpack('H*', substr(Digest::SHA::sha256($buf . time() . $$ . rand()), 0, 8));
        return $id unless -e "$backup/research-$id" || -l "$backup/research-$id";
    }
    die "cannot allocate a research run id\n";
}
sub seal_status { # ledger path -> ok | tamper | none
    my $b = shift; my $k = key_of($b);
    return 'none' if $k eq '';
    my $v = $k =~ /\Av2:[0-9a-f]{64}\z/ ? 2 : $k =~ /\A[0-9a-f]{32}\z/ ? 1 : 0;
    return 'tamper' unless $v == 2 ? run_id($b) : $v == 1 && !-e "$b/run.id";
    $k eq digest($b, $v) ? 'ok' : 'tamper'
}
sub rekey { # ledger path [, seal version] -> the seal of the files as they are now; a ledger keeps the version it was sealed in
    my ($b, $v) = @_;
    $v //= key_of($b) =~ /\Av2:/ ? 2 : 1;
    my $key = digest($b, $v);
    die "cannot seal an incomplete research ledger\n" unless length $key;
    my ($h, $tmp) = File::Temp::tempfile('.key-XXXX', DIR => $b, UNLINK => 1);
    print {$h} "$key\n" or die "cannot write the seal: $!\n";
    close $h or die "cannot close the seal: $!\n";
    rename $tmp, "$b/.key" or die "cannot publish the seal: $!\n";
}

if ($sub eq 'seal') { # dir -> ok | tamper | none
    my $d = shift; print seal_status(base($d)), "\n"; exit 0;
}
if ($sub eq 'run') { # dir -> the id of the run active in it, 'legacy' for one from before the ids; exit 3 none, 4 tamper
    my $b = base(shift); my $st = seal_status($b);
    if ($st eq 'ok') { print(run_id($b) || 'legacy', "\n"); exit 0 }
    print "$st\n"; exit($st eq 'none' ? 3 : 4);
}
if ($sub eq 'init') { # dir profile question -> starts one run; a second run in the same directory is refused
    my ($d, $prof, $question) = (shift, shift // 'standard', shift);
    die "the profile must be standard or light\n" unless $prof =~ /^(?:standard|light)$/;
    die "init needs the question\n" unless defined $question && $question =~ /\S/;
    my $b = base($d);
    if (key_of($b) ne '') { print "exists\n"; exit 0 }
    if (-d $b) { # a research directory without its seal: it is used again only while it holds nothing (an init that was
        # interrupted before the seal was written). With ledger rows in it, this script did not seal it or its .key was
        # removed by hand: nothing in it is overwritten, least of all by a fresh run that would make it trusted again
        # (profile.tsv is init's own file, so a light run interrupted mid-init still starts over)
        my @left = grep { -s "$b/$_" } (grep { $_ ne 'profile.tsv' } @FILES), 'question.txt', 'run.id';
        die "there is a research directory without its seal in $b, and it holds a ledger (" . join(' ', @left) . "): "
            . "research_ctl.sh did not write it that way, or its .key was removed. Nothing in it is overwritten; "
            . "move it away by hand to start a new run here\n" if @left;
    }
    my $id = new_run_id("$d/docs/.local/backup");
    my $active = $b;
    $b = File::Temp::tempdir('.research-init-XXXXXX', DIR => "$d/docs/.local", CLEANUP => 1);
    for (@FILES) { open my $h, '>', "$b/$_" or die "cannot write $b/$_: $!\n"; close $h }
    put("$b/profile.tsv", [[$prof]]) if $prof ne 'standard'; # standard is the empty file: a ledger without one is standard too
    open my $r, '>', "$b/run.id" or die "cannot write $b/run.id: $!\n"; print {$r} "$id\n"; close $r;
    open my $q, '>', "$b/question.txt" or die "cannot write $b/question.txt: $!\n"; print {$q} "$question\n"; close $q;
    rekey($b, 2); # the question and the id are the run's from its first moment on: sealed before anything else is written
    rename $b, $active or die "cannot publish the new research ledger: $!\n";
    print "started $id\n"; exit 0;
}
if ($sub eq 'lookup') { # dir run-id claim-id -> one line about that claim of that run, the run active or archived: the row
    # export gives it, its run id first, once that ledger is sealed, its verify gate has passed and the claim is confirmed;
    # else one word for research_ctl.sh to say: none | ambiguous | tamper | gate | noclaim | unconfirmed< TAB verdict >
    my ($d, $rid, $cid) = (shift, shift, shift);
    die "usage: _research_ledger.pl lookup <dir> <run id> <claim id>\n"
        unless defined $cid && $rid =~ /\Ar[0-9a-f]{16}\z/ && $cid =~ /\Ac\d{2,}\z/;
    my $archived = "$d/docs/.local/backup/research-$rid";
    my @found = grep { run_id($_) eq $rid } (base($d));
    push @found, $archived if -e $archived || -l $archived;
    if (!@found) { print "none\n"; exit 0 }
    if (@found > 1) { print "ambiguous\n"; exit 0 }
    my $b = $found[0]; my $st = seal_status($b);
    if ($st ne 'ok' || run_id($b) ne $rid) { print "tamper\n"; exit 0 }
    load_ledger($b);
    if (my $n = grep { (tally($_->[0]))[2] eq 'open' } verify_list()) { print "gate\t$n\n"; exit 0 }
    my ($c) = grep { $_->[0] eq $cid } @$C;
    if (!$c) { print "noclaim\n"; exit 0 }
    my $verdict = verdict_of($c);
    if ($verdict ne 'confirmed') { print "unconfirmed\t$verdict\n"; exit 0 }
    my %su = map { $_->[0] => $_->[1] } @$S; my %fq = map { $_->[0] => $_->[1] } @$F;
    print join("\t", $rid, $c->[0], $c->[1], $su{$c->[1]} // '', $fq{$c->[1]} // '', $c->[5] || 'unchecked',
        independence_of($c->[0]), $c->[3], $c->[4]), "\n";
    exit 0;
}
# ---- every subcommand below reads the run: no run, or a ledger edited by hand, stops here
my $dir = shift or die "no directory\n";
my $st = seal_status(base($dir));
die "no research run in $dir (research_ctl.sh init first)\n" if $st eq 'none';
die "LEDGER TAMPER: the ledger of $dir was edited by hand\n" if $st ne 'ok';
load_ledger(base($dir));

sub load_ledger { # ledger path (its seal has just been checked) -> the rows and the budget of that run, in the globals
    my $b = shift;
    $B = $b;
    ($A, $S, $F, $C, $V, $P) = map { rows("$B/$_") } @FILES;
    # the profile is part of the sealed ledger: light is a smaller run (fewer angles, sources and voted claims), the same rules
    $PROFILE = @$P ? $P->[0][0] : 'standard';
    ($MAX_FETCH, $MAX_CLAIMS, $MAX_ANGLES) = (15, 25, 6);
    if ($PROFILE eq 'light') { $MAX_FETCH = 6; $MAX_CLAIMS = 6; $MAX_ANGLES = 3 }
    %ON_LIST = map { $_->[0] => 1 } verify_list();
}

# the verify list: the central claims that are verified, best first — importance, then the quality of their source, then
# the id — at most MAX_CLAIMS. One list answers every question about it (verify open, verify task, the gate, export,
# next_step, status): a claim it shows is one the gate asks for, and no other. The gate once took the first MAX_CLAIMS
# central claims by id while verify open showed the best MAX_CLAIMS by source; with more central claims than the budget
# it then asked for verdicts on claims the list had never shown, and no run could pass it by the documented route
sub verify_list {
    my %fq = map { $_->[0] => $_->[1] } @$F;
    my @rank = sort { $IMP{$a->[2]} <=> $IMP{$b->[2]} || $QUAL{$fq{$a->[1]} // 4} <=> $QUAL{$fq{$b->[1]} // 4} || $a->[0] cmp $b->[0] } grep { $_->[2] eq 'central' } @$C;
    @rank > $MAX_CLAIMS ? @rank[0 .. $MAX_CLAIMS - 1] : @rank
}

sub next_id { # rows, prefix -> one above the highest id ever given: a dropped row keeps its number, none is reused
    my ($r, $p) = @_; my $n = 0;
    for (@$r) { $n = $1 if $_->[0] =~ /^$p(\d+)$/ && $1 > $n }
    sprintf '%s%02d', $p, $n + 1;
}
sub clean { # a tab or newline in a value would split the row or forge one: both become one space
    my $v = shift; $v =~ s/[\t\r\n]+/ /g; $v =~ s/ +$//; $v
}

sub slurp { my $f = shift; open my $h, '<:raw', $f or return ''; local $/; my $t = <$h>; close $h; defined $t ? $t : '' }
sub page_text { # a fetched page (html or plain text) -> its text: scripts, styles and tags gone, entities decoded
    my $t = shift;
    $t =~ s{<(script|style|noscript)\b.*?</\1\s*>}{ }gis;
    $t =~ s/<!--.*?-->/ /gs;
    $t =~ s/<[^>]*>/ /g;
    my %e = (amp => '&', lt => '<', gt => '>', quot => '"', apos => "'", nbsp => ' ', ndash => '-', mdash => '-',
             rsquo => "'", lsquo => "'", ldquo => '"', rdquo => '"', hellip => '...');
    $t =~ s/&#x([0-9a-f]+);/Encode::encode('UTF-8', chr(hex $1))/gie;
    $t =~ s/&#(\d+);/Encode::encode('UTF-8', chr($1))/ge;
    $t =~ s/&([a-z]+);/exists $e{lc $1} ? $e{lc $1} : ' '/ge;
    $t
}
sub squash { # text -> the form two spellings of one sentence share: lower case, no white space, no markup or quote marks
    my $t = shift;
    $t =~ s/\xE2\x80[\x98\x99\x9C\x9D]//g; $t =~ s/\xE2\x80[\x93\x94]/-/g; $t =~ s/\xC2\xA0/ /g;
    $t = lc $t;
    $t =~ s/[\s*`_#>|\\"']+//g;
    $t
}
sub squash_words { # text -> squash without its punctuation: the words alone. The comparison of a clause claim
    # with its quote ignores punctuation: the words must be the source's own, but a driver who dropped a comma, added
    # a full stop or typed a half-width colon has not paraphrased anything. The page check keeps its strict comparison
    my $t = squash(shift);
    $t =~ s/[.,;:!?()\[\]{}]//g; # the ASCII ones
    $t =~ s/(?:\xEF\xBC\x8C|\xE3\x80\x82|\xE3\x80\x81|\xEF\xBC\x9B|\xEF\xBC\x9A|\xEF\xBC\x81|\xEF\xBC\x9F|\xEF\xBC\x88|\xEF\xBC\x89|\xE3\x80\x8A|\xE3\x80\x8B|\xE3\x80\x8C|\xE3\x80\x8D)//g; # and the CJK ones
    $t
}
sub quote_segments { # a quote -> what must appear on the page: its parts between ellipses, squashed. Every part is
    # checked, the short ones included: a part that rides along unchecked is a part the report may quote and that
    # nobody ever verified against the page
    my $q = shift;
    grep { length } map { squash($_) } split /\xE2\x80\xA6|\.\.\.|\[\.\.\.\]/, $q
}

if ($sub eq 'angle_add') { # dir label query rationale -> the id
    die "at most $MAX_ANGLES angles\n" if @$A >= $MAX_ANGLES;
    my ($label, $query, $why) = map { clean(shift) } 1 .. 3;
    my $id = sprintf 'a%02d', scalar(@$A) + 1;
    push @$A, [$id, $label, $query, $why // ''];
    put("$B/angles.tsv", $A); rekey($B);
    print "$id\n"; exit 0;
}
if ($sub eq 'source_take') { # dir locator title angle relevance -> taken <id> | dupe <id> | budget <dropped id>
    my ($url, $title, $angle, $rel) = map { clean(shift) } 1 .. 4;
    die "relevance must be high, medium or low\n" unless exists $REL{$rel};
    my $lp = loc_parts($url); # refuses what is neither an http(s) page nor a local locator
    my $key = loc_key($lp);
    if (my $path = loc_path($lp)) {
        die "$path looks like a secret file; it is never fetched or cached\n" if secret_hit($path);
    }
    for my $r (@$S) { if ($r->[2] eq $key) { print "dupe $r->[0]\n"; exit 0 } }
    my $id = next_id($S, "s");
    # the budget: MAX_FETCH sources in all; once it is spent only a high-relevance result still gets in,
    # and it takes the place of the lowest-relevance one already taken (that one is dropped, never fetched)
    # the budget counts active sources that did not fail or prove unreliable: a dead page frees its slot for backfill
    my %dead = map { $_->[0] => 1 } grep { $_->[1] eq 'failed' || $_->[1] eq 'unreliable' } @$F;
    my @live = grep { ($_->[6] // 'active') eq 'active' && !$dead{$_->[0]} } @$S;
    if (@live >= $MAX_FETCH) {
        # only a source not fetched yet can be displaced: one that has been fetched has its claims in the ledger
        my %done = map { $_->[0] => 1 } @$F;
        my ($worst) = sort { $REL{$b->[5]} <=> $REL{$a->[5]} || $a->[0] cmp $b->[0] } grep { !$done{$_->[0]} } @live;
        if ($worst && $REL{$rel} < $REL{$worst->[5]}) { $_->[6] = 'dropped' for grep { $_->[0] eq $worst->[0] } @$S; print "budget $worst->[0]\n" }
        else { print "budget -\n"; exit 0 }
    }
    # the ledger keeps the locator as it was given, except for the path of a repo source: it is normalised, so the row
    # names the file that can be read (git takes no ".." in a tree path) and agrees with the key it is deduplicated by
    my $stored = $lp->{kind} eq 'repo' ? "repo:$lp->{repo}\@$lp->{commit}:$lp->{path}$lp->{hint}" : $url;
    push @$S, [$id, $stored, $key, $title, $angle, $rel, 'active'];
    put("$B/sources.tsv", $S); rekey($B);
    print "taken $id\n"; exit 0;
}
sub norm_one { # url -> its dedup key: scheme-independent, host without www. and port, path without a trailing slash,
    # tracking parameters dropped, everything lower-cased. The bundled workflow keeps a path's case; here a page
    # fetched twice under two spellings would be two sources with two sets of claims, so the key is the stricter one
    my $u = shift; $u =~ s/^\s+|\s+$//g;
    unless ($u =~ m{^[a-z][a-z0-9+.-]*://(?:[^/?#\\]*@)?(?:www\.)?([^/:?#@\\]+)(?::\d+)?([^?#]*)(?:\?([^#]*))?}i) { return lc $u }
    my ($h, $p, $q) = ($1, $2, $3 // '');
    $p =~ s{/$}{};
    my @k = grep { length && !/^(?:utm_[^=]*|gclid|fbclid|msclkid)(?:=|$)/i } split /&/, $q;
    lc($h) . lc($p) . (@k ? '?' . lc(join('&', @k)) : '');
}
if ($sub eq 'source_fetch') { # dir id quality [date] -> records the fetch; a failed or unreliable source yields no claims
    my ($id, $q, $date) = (shift, shift, shift // '');
    die "quality must be one of: " . join(' ', sort keys %QUAL) . "\n" unless exists $QUAL{$q};
    my ($s) = grep { $_->[0] eq $id } @$S or die "no source $id\n";
    die "source $id was dropped for the fetch budget: it is not fetched\n" if ($s->[6] // 'active') eq 'dropped';
    # the host rule: a page from a user-generated host is no better than the ceiling of its kind, whatever the scout said;
    # a local source is capped by what its path is (source and tests are primary, prose and third-party text secondary)
    my $lp = loc_parts($s->[1]); my $note = '';
    if ($lp->{kind} eq 'http') {
        my $ceil = host_ceiling($s->[2]);
        if (defined $ceil && $QUAL{$q} < $QUAL{$ceil}) { $note = " (the scout said $q; the host rule caps it at $ceil)"; $q = $ceil }
    } elsif (my $path = loc_path($lp)) {
        die "$path looks like a secret file; it is never fetched or cached\n" if secret_hit($path);
        my $ceil = local_ceiling($path);
        if (defined $ceil && $QUAL{$q} < $QUAL{$ceil}) { $note = " (the scout said $q; the local rule caps it at $ceil)"; $q = $ceil }
    }
    @$F = grep { $_->[0] ne $id } @$F;
    push @$F, [$id, $q, clean($date)];
    put("$B/fetch.tsv", $F); rekey($B);
    print "fetched $id $q$note\n"; exit 0;
}
if ($sub eq 'claim_add') { # dir source id claim quote importance -> the id
    my ($sid, $claim, $quote, $imp) = map { clean(shift) } 1 .. 4;
    die "importance must be central, clause, supporting or tangential\n" unless exists $IMP{$imp};
    my ($s) = grep { $_->[0] eq $sid } @$S or die "no source $sid\n";
    my ($f) = grep { $_->[0] eq $sid } @$F or die "source $sid was not fetched (research_ctl.sh source fetch first)\n";
    die "a source of quality $f->[1] yields no claims\n" if $f->[1] eq 'failed' || $f->[1] eq 'unreliable';
    die "the claim and its quote must not be empty\n" unless length $claim && length $quote;
    # the parts of the quote are what the page is checked against. A quote with nothing to check (only ellipses, or
    # only markup) is no quote at all: it would be "checked" against the page without ever being looked for, and the
    # claim resting on it would be confirmed by a check that checked nothing
    my @segs = quote_segments($quote);
    die "the quote has no text to check against the page: an ellipsis is not a quote — quote the page, do not paraphrase it\n"
        unless @segs;
    # the page check (done by research_ctl.sh, which fetched the page): a page that is gone yields no claim, a quote
    # that is not on the page is refused, a page that could not be read leaves the quote "unchecked" (said so on
    # every later line); the checksum of the page the quote was found on is kept in the row
    my ($status, $page) = (shift // '', shift // '');
    my ($check, $sha) = ('unchecked', '');
    my $lp = loc_parts($s->[1]);
    my $local = $lp->{kind} ne 'http';
    # an mcp source has no page of its own: the snapshot taken for it is the page its quotes are checked against
    die "an mcp source needs source snapshot first (research_ctl.sh source snapshot <dir> $sid <file>)\n"
        if $lp->{kind} eq 'mcp' && !($status =~ /^2\d\d$/ && length $page && -f $page && -s $page);
    die "source $sid answers HTTP $status: the page is gone, so no quote can come from it (research_ctl.sh source fetch <dir> $sid failed)\n"
        if $status =~ /^(?:404|410)$/;
    # an http page is text once its markup is gone, and a page with less text than that is a script shell or a stub;
    # a local file is its own text, and however short it is what it says can be checked
    my $body = ($status =~ /^2\d\d$/ && length $page && -f $page) ? slurp($page) : '';
    my $text = $local ? squash($body) : squash(page_text($body));
    if (length($text) >= ($local ? 1 : 300)) { # a page with less text than that is a script shell or a stub: nothing to check against
        for my $seg (@segs) {
            die "the quote is not on the page of source $sid (checked against the page itself): \"" . substr($seg, 0, 60)
                . "\" — quote the page, do not paraphrase it\n" if index($text, $seg) < 0;
        }
        $check = 'ok'; $sha = Digest::MD5::md5_hex($body);
    }
    # a clause is verified by its quote alone (no vote): only a verbatim clause of a primary source whose quote was checked
    # against the page can count, so the rule is decided here, not left to a later reading of the row
    die "a clause claim comes from a primary source only (source $sid is $f->[1]): use supporting, or a central claim that is voted on\n"
        if $imp eq 'clause' && $f->[1] ne 'primary';
    die "a clause claim needs its quote checked against the page (the quote is \"unchecked\": the page could not be read whole): quote the page, or use supporting\n"
        if $imp eq 'clause' && $check ne 'ok';
    # a clause is the source's own sentence: the claim must be a verbatim part of the quote, not a reading of it. The
    # quote is checked against the page, so a part of the quote is on the page; a claim drawn from it (an inference, a
    # paraphrase, a sentence about something else) is not, and nobody votes on a clause
    if ($imp eq 'clause') {
        die "a clause claim from a local source needs a quote of at least $LOCAL_CLAUSE_MIN_QUOTE characters (this one has "
            . char_len($quote) . "): nobody votes on a clause, so its quote must stand on its own against a reading out of "
            . "context — quote the whole sentence, or mark the claim central so it gets voted\n"
            if $local && char_len($quote) < $LOCAL_CLAUSE_MIN_QUOTE;
        # the words of the claim must be inside one of the quote's parts; punctuation is not compared, so a
        # driver who dropped a comma or added a full stop has not paraphrased anything
        my $sc = squash_words($claim);
        die "a clause claim must be a verbatim part of its quote (the quote is checked against the page): \"$claim\" is not in "
            . "\"$quote\" — quote the source's own words, or mark the claim central so it gets voted\n"
            unless length($sc) && grep { index(squash_words($_), $sc) >= 0 } @segs;
    }
    my $id = sprintf 'c%02d', scalar(@$C) + 1;
    push @$C, [$id, $sid, $imp, $claim, $quote, $check, $sha];
    put("$B/claims.tsv", $C); rekey($B);
    print "$id $check\n"; exit 0;
}
if ($sub eq 'vote') { # dir claim id, vote no, refuted|upheld, high|medium|low, evidence [counter source] -> recorded
    # at file level the arguments are in @ARGV (shift without a name takes from it); they are taken once, by position
    # the echo is the start of the claim's own text, copied from the verifier's reply: a vote carried to the wrong
    # claim id (a verifier's answer filed under its neighbour) does not match and is refused
    my @a = @ARGV;
    my $cid = clean($a[0] // ''); my $echo = clean($a[1] // ''); my $no = $a[2] // ''; my $verdict = $a[3] // '';
    my $conf = $a[4] // ''; my $ev = clean($a[5] // ''); my $counter = clean($a[6] // '');
    my ($c) = grep { $_->[0] eq $cid } @$C or die "no claim $cid\n";
    die "claim $cid is $c->[2], not central: only central claims are voted on\n" unless $c->[2] eq 'central';
    die "claim $cid is beyond the claim budget: only the claims on the verify list are voted on (research_ctl.sh verify open)\n"
        unless $ON_LIST{$cid};
    my ($ne, $nc) = (squash($echo), squash($c->[3]));
    my $need = length($nc) < 12 ? length($nc) : 12;
    die "the echo of the claim is too short: copy at least its first words ($need characters once white space is dropped)\n"
        if length($ne) < $need;
    die "the echo does not match claim $cid (\"" . substr($c->[3], 0, 50) . "…\"): this vote belongs to another claim — check the claim id the verifier was given\n"
        if index($nc, $ne) < 0;
    die "the vote number must be 1..$VOTES\n" unless $no =~ /^[1-9]\d*$/ && $no <= $VOTES;
    die "the verdict must be refuted, upheld or unverifiable\n" unless $verdict =~ /^(?:refuted|upheld|unverifiable)$/;
    die "the confidence must be high, medium or low\n" unless $conf =~ /^(?:high|medium|low)$/;
    die "a vote carries evidence: a specific reason, not a bare verdict\n" unless length $ev;
    die "vote $no on $cid is already recorded\n" if grep { $_->[0] eq $cid && $_->[1] == $no } @$V;
    # who cast it (always written; empty used to mean "independent", which let a driver-forged vote look attested):
    #   RESEARCH_VOTER=self       -> self (driver cast it; disclosure)
    #   RESEARCH_VOTER=dN         -> dispatch:dN (bound to a subagent dispatch id)
    #   unset / anything else blank -> unattested (recorded, but never called independent)
    my $raw = $ENV{RESEARCH_VOTER} // '';
    my $voter;
    if ($raw eq 'self') { $voter = 'self' }
    elsif ($raw =~ /\A(?:dispatch:)?(d[0-9]+)\z/) { $voter = "dispatch:$1" }
    elsif ($raw eq '') { $voter = 'unattested' }
    else { die "RESEARCH_VOTER must be self, dN (a dispatch id), or empty (unattested); got \"$raw\"\n" }
    # one dispatch id, one vote per claim: the two votes that settle a claim must come from two different
    # verifiers, and a dispatch id that votes twice is one verifier in two hats — it would launder one verifier into
    # a claim the ledger calls attested. A self vote is the driver checking itself: it is disclosed as such (self,
    # never attested) and the report's limitations have to say so, which is what references/verify.md asks for when the
    # host has no subagents to dispatch. An anonymous vote may be cast twice for the same reason: nothing shows that
    # it is the same person, and it stays unattested, which is no proof of independent verification
    die "the voter $voter already voted on $cid: one voter, one vote per claim — the two votes that settle a claim must come from two different verifiers\n"
        if $voter =~ /^dispatch:/ && grep { $_->[0] eq $cid && voter_of($_) eq $voter } @$V;
    push @$V, [$cid, $no, $verdict, $conf, $ev, $counter, $voter];
    put("$B/votes.tsv", $V); rekey($B);
    my $tag = $voter eq 'self' ? ' (self-cast)' : $voter =~ /^dispatch:/ ? " ($voter)" : ' (unattested)';
    print "recorded $cid vote $no $verdict $conf$tag\n"; exit 0;
}
sub host_ceiling { # source key (host/path) -> the worst quality its host allows, or undef: user-generated hosts are no primary
    my $k = shift; my ($h) = $k =~ m{^([^/?#]+)};
    return undef unless defined $h;
    # the table is data, not code: references/host-ceiling.tsv (host<TAB>forum|blog, # comments), next to this script's skill
    my $tbl = ($ENV{RESEARCH_HOST_TABLE} // '') ne '' ? $ENV{RESEARCH_HOST_TABLE}
            : do { require File::Basename; File::Basename::dirname(Cwd::abs_path($0)) . '/../references/host-ceiling.tsv' };
    open my $th, '<', $tbl or die "the host table $tbl is missing: it is part of the research skill\n";
    while (my $l = <$th>) {
        chomp $l; next if $l =~ /^\s*(?:#|$)/;
        my ($d, $lv) = split /\t/, $l;
        next unless defined $lv && exists $QUAL{$lv};
        return $lv if $h eq $d || $h =~ /\.\Q$d\E$/;
    }
    undef
}
sub tally { # claim id -> (upheld, refuted, verdict); verdict: confirmed | refuted | unverifiable | open
    # Two refutations kill a claim; two upheld confirm it: the third vote is cast only on a split (one each) or when the
    # first two are unverifiable with a refutation between them. Two unverifiable votes close it unverifiable: no refutation.
    # After three votes with no two in agreement it is unverifiable, a conclusion the gate accepts and the report never
    # states as a finding. A short count is a run not finished, never a finding. Order of the votes does not matter.
    my $cid = shift;
    my @v = grep { $_->[0] eq $cid } @$V;
    my $up = grep { $_->[2] eq 'upheld' } @v;
    my $re = grep { $_->[2] eq 'refuted' } @v;
    my $un = grep { $_->[2] eq 'unverifiable' } @v;
    return ($up, $re, 'refuted') if $re >= $KILL;
    return ($up, $re, 'confirmed') if $up >= $AGREE;
    return ($up, $re, 'unverifiable') if $un >= $AGREE || @v >= $VOTES;
    return ($up, $re, 'open');
}
sub verdict_of { # claim row -> the verdict the report and the status see: a supporting or tangential claim is not voted,
    # and neither is a central claim beyond the claim budget (not on the verify list): both are unvetted, a conclusion
    # that holds the gate open for nothing and is never a finding. Such a claim used to stay "open" for good
    # A clause (a verbatim clause of a primary source, quote checked against the page) is confirmed by that check alone
    my $c = shift;
    if ($c->[2] eq 'clause') {
        my ($q) = map { $_->[1] } grep { $_->[0] eq $c->[1] } @$F;
        return ($q // '') eq 'primary' && ($c->[5] // '') eq 'ok' ? 'confirmed' : 'unvetted';
    }
    return 'unvetted' unless $c->[2] eq 'central' && $ON_LIST{$c->[0]};
    (tally($c->[0]))[2]
}
sub voter_of { # vote row -> self | dispatch:dN | unattested (legacy empty column = unattested)
    my $v = shift;
    my $raw = $v->[6] // '';
    return 'self' if $raw eq 'self';
    return $raw if $raw =~ /\Adispatch:d[0-9]+\z/;
    return 'unattested'; # empty, missing, or anything else that is not an attestation
}
sub independence_rows { # vote rows -> attested | single-dispatch | self | mixed | unattested: who cast them
    # "independent" is retired: a blank voter used to mean that, which made forged votes look attested. "attested" now
    # means two different dispatch ids: one verifier voting twice is one verifier, and the two votes that settle a
    # claim must come from two different ones. One dispatch id alone is "single-dispatch": a receipt, but no proof
    # that two verifiers looked at the claim
    return 'unattested' unless @_;
    my (%k, %d);
    for my $row (@_) {
        my $t = voter_of($row);
        $k{ $t eq 'self' ? 'self' : $t =~ /^dispatch:/ ? 'dispatch' : 'unattested' } = 1;
        $d{$t} = 1 if $t =~ /^dispatch:/;
    }
    return 'unattested' if $k{unattested};
    return 'mixed' if $k{self} && $k{dispatch};
    return 'self' if $k{self};
    return 'attested' if keys(%d) >= 2;
    return 'single-dispatch';
}
sub independence_of { # claim id -> the disclosure of the votes on that claim (a disclosure, not a gate)
    my $cid = shift;
    independence_rows(grep { $_->[0] eq $cid } @$V)
}
sub run_independence { # whole-run disclosure for status
    independence_rows(@$V)
}
if ($sub eq 'tally') { my ($u, $r, $t) = tally(shift); print "$u $r $t\n"; exit 0 }
if ($sub eq 'verify_open') { # the verify list, one line per claim: id<TAB>source id<TAB>importance<TAB>claim<TAB>quote<TAB>url<TAB>quote check
    my (%su) = map { $_->[0] => $_->[1] } @$S;
    print join("\t", $_->[0], $_->[1], $_->[2], $_->[3], $_->[4], $su{$_->[1]} // '', $_->[5] || 'unchecked'), "\n" for verify_list();
    exit 0;
}
sub pool_health { # -> (usable sources with >=1 claim, primary/secondary sources with >=1 checked quote, budget slots left)
    my %live = map { $_->[0] => $_ } grep { ($_->[6] // 'active') eq 'active' } @$S;
    my %fq = map { $_->[0] => $_->[1] } @$F;
    my (%has_claim, %auth_ok);
    for my $c (@$C) {
        my $sid = $c->[1];
        next unless $live{$sid};
        my $q = $fq{$sid} // '';
        next if $q eq 'failed' || $q eq 'unreliable';
        $has_claim{$sid} = 1;
        $auth_ok{$sid} = 1 if ($q eq 'primary' || $q eq 'secondary') && ($c->[5] // '') eq 'ok';
    }
    my $live_usable = grep { my $q = $fq{$_} // ''; $q ne 'failed' && $q ne 'unreliable' } keys %live;
    my $left = $MAX_FETCH - $live_usable;
    $left = 0 if $left < 0;
    (scalar(keys %has_claim), scalar(keys %auth_ok), $left)
}
# One number-with-a-unit recognizer, used by report_check and by the quant_central count. Arabic digits only; the unit list
# is x ×  倍 % 秒 分钟 毫秒 ms s MB GB KB 个 条 次 天 年. A number led by 第 (第 3 个) is an ordinal, and a 4-digit year (2024年)
# is a calendar date: neither is a quantity.
my $UNIT = qr/(?:[xX]|\xC3\x97|\xE5\x80\x8D|%|\xEF\xBC\x85|\xE7\xA7\x92|\xE5\x88\x86\xE9\x92\x9F|\xE6\xAF\xAB\xE7\xA7\x92|ms\b|s\b|MB|GB|KB|\xE4\xB8\xAA|\xE6\x9D\xA1|\xE6\xAC\xA1|\xE5\xA4\xA9|\xE5\xB9\xB4)/;
my $NUMTOK = qr/(?<![\d.])(?<!\xE7\xAC\xAC)(?<!\xE7\xAC\xAC )(?!\d{4}\xE5\xB9\xB4)\d+(?:\.\d+)?(?:\s*(?:[-~]|\xE2\x80[\x93\x94])\s*\d+(?:\.\d+)?)?\s*$UNIT(?![A-Za-z])/;
sub has_quant { my $t = shift; $t =~ $NUMTOK ? 1 : 0 }
if ($sub eq 'pool_note') {
    exit 0 unless @$C;
    my ($usable, $auth_ok, $left) = pool_health();
    my ($min_usable, $min_auth) = $PROFILE eq 'light' ? (2, 1) : (4, 2); # a light run is meant to be small: its own floor
    if ($usable < $min_usable || $auth_ok < $min_auth) {
        my $tail = $left > 0
            ? "$left fetch slot(s) left) — consider backfill search for independent benchmarks or primary docs"
            : "0 fetch slot(s) left) — note this source-pool gap in report limitations";
        print "thin source pool (usable=$usable, primary/secondary with checked quotes=$auth_ok; $tail\n";
    }
    my $conf = grep { verdict_of($_) eq 'confirmed' } @$C;
    my $n_central = grep { $_->[2] eq 'central' } @$C;
    my $quant = grep { $_->[2] eq 'central' && has_quant($_->[3]) } @$C;
    # clause-only runs (text comparisons) confirm without any central claim: the NOTE would be a false alarm every time
    print "no central claim carries a number with a unit (quant_central=0): a checkpoint for one more search for a measured figure, or say so in the limitations\n" if $conf >= 1 && $n_central >= 1 && $quant == 0;
    my $quant_conf = grep { $_->[2] eq 'central' && has_quant($_->[3]) && verdict_of($_) eq 'confirmed' } @$C;
    print "no confirmed claim carries a number with a unit (quant_confirmed=0; $quant central claim(s) with one did not survive verification): the figures are unverified, so a checkpoint for a measured figure from another source, or say so in the limitations\n" if $conf >= 1 && $quant >= 1 && $quant_conf == 0;
    exit 0;
}
if ($sub eq 'stats') { # key<TAB>value lines: what a gate or a status line needs
    my %live = map { $_->[0] => 1 } grep { ($_->[6] // 'active') eq 'active' } @$S;
    my %fetched = map { $_->[0] => 1 } @$F;
    my %n = (open => 0, confirmed => 0, refuted => 0, unverifiable => 0, unvetted => 0);
    $n{ verdict_of($_) }++ for @$C;
    my ($usable, $auth_ok) = pool_health();
    # the votes counted by who cast them. The independence line below is the judgement on them, and it calls a run
    # attested only when two different dispatch ids are among its votes
    my $nself = scalar(grep { voter_of($_) eq 'self' } @$V);
    my $nun = scalar(grep { voter_of($_) eq 'unattested' } @$V);
    my $natt = scalar(grep { voter_of($_) =~ /^dispatch:/ } @$V);
    print "run\t" . (run_id($B) || 'legacy') . "\n";
    print "profile\t$PROFILE\n";
    print "independence\t" . run_independence() . "\n";
    print "angles\t" . scalar(@$A) . "\n";
    print "sources\t" . scalar(keys %live) . "\n";
    print "dropped\t" . (scalar(@$S) - scalar(keys %live)) . "\n";
    print "fetched\t" . scalar(grep { $live{$_} } keys %fetched) . "\n";
    print "pending\t" . scalar(grep { $live{$_} && !$fetched{$_} } keys %live) . "\n";
    print "usable_sources\t$usable\n";
    print "authoritative_ok\t$auth_ok\n";
    print "claims\t" . scalar(@$C) . "\n";
    print "self_votes\t$nself\n";
    print "attested_votes\t$natt\n";
    print "unattested_votes\t$nun\n";
    print "quant_central\t" . scalar(grep { $_->[2] eq 'central' && has_quant($_->[3]) } @$C) . "\n";
    print "quant_confirmed\t" . scalar(grep { $_->[2] eq 'central' && has_quant($_->[3]) && verdict_of($_) eq 'confirmed' } @$C) . "\n";
    my @tv = verify_list(); # a list in scalar context would be its last element
    print "to_verify\t" . scalar(@tv) . "\n";
    print "$_\t" . ($n{$_} // 0) . "\n" for qw(open confirmed refuted unverifiable unvetted);
    exit 0;
}
if ($sub eq 'verify_gate') { # exit 0 when every claim on the verify list has a verdict; else exit 3 and one line
    # per unfinished claim: id, votes cast, of VOTES, the claim
    my @open = grep { (tally($_->[0]))[2] eq 'open' } verify_list();
    exit 0 unless @open;
    for my $c (@open) { # votes cast = every vote on the claim, an unverifiable one included
        my $cid = $c->[0];
        print join("\t", $cid, scalar(grep { $_->[0] eq $cid } @$V), $VOTES, $c->[3]), "\n";
    }
    exit 3;
}
if ($sub eq 'export' || $sub eq 'export_refs') { # the confirmed claims, for another skill to read: claim id, source id, url, quality, quote check,
    # independence, claim, quote — one TSV row each. Only once the gate has passed (every claim on the verify list has a verdict).
    my $id = run_id($B);
    exit 0 if $sub eq 'export_refs' && !$id;
    my @rank = verify_list();
    if (my $n = grep { (tally($_->[0]))[2] eq 'open' } @rank) { print "gate\t$n\n"; exit 3 }
    my %su = map { $_->[0] => $_->[1] } @$S; my %fq = map { $_->[0] => $_->[1] } @$F;
    for my $c (@rank, grep { $_->[2] eq 'clause' } @$C) {
        next unless verdict_of($c) eq 'confirmed';
        print join("\t", ($sub eq 'export_refs' ? ($id) : ()), $c->[0], $c->[1], $su{$c->[1]} // '', $fq{$c->[1]} // '', $c->[5] || 'unchecked', independence_of($c->[0]), $c->[3], $c->[4]), "\n";
    }
    exit 0;
}
if ($sub eq 'claim_list') { # verdict<TAB>source id<TAB>claim id<TAB>importance<TAB>claim<TAB>url: confirmed, refuted, open
    my %su = map { $_->[0] => $_->[1] } @$S;
    my %order = (confirmed => 0, refuted => 1, unverifiable => 2, unvetted => 3, open => 4);
    my @l = map { [ verdict_of($_), $_->[1], $_->[0], $_->[2], $_->[3], $su{$_->[1]} // '', $_->[5] || 'unchecked' ] } @$C;
    @l = sort { $order{$a->[0]} <=> $order{$b->[0]} || $IMP{$a->[3]} <=> $IMP{$b->[3]} || $a->[2] cmp $b->[2] } @l;
    print join("\t", @$_), "\n" for @l;
    exit 0;
}
sub num_key { # a number with its unit -> the spelling both the report and the ledger text are compared in
    my $t = shift; $t =~ s/\s+//g; $t = lc $t;
    $t =~ s/\xE2\x80[\x93\x94]|~/-/g; $t =~ s/\xC3\x97/x/g; $t =~ s/\xE5\x80\x8D/x/g; $t =~ s/\xEF\xBC\x85/%/g; $t
}
sub num_keys { # texts -> { num_key of every number with a unit in them => 1 }: the ledger's numbers as a set, each one
    # taken whole, with the recognizer the report's own numbers come from. (They were joined into one string that was
    # then searched for the report's number as a substring: 5ms was "spelled" in 15ms, 3 天 in 13 天, 0.5% in 10.5%.)
    my %k;
    for my $t (@_) { while ($t =~ /($NUMTOK)/g) { my $tok = $1; $k{num_key($tok)} = 1 } }
    \%k
}
if ($sub eq 'report_check') { # dir report file -> problem<TAB>line<TAB>text | note<TAB>text | cited<TAB>n; exit 1 on a problem
    # Structure only: which claim ids the report names and where, and whether each number with a unit is spelled in
    # a confirmed claim or its quote. What the report says about them is for the reader, not for this check.
    my $file = shift; open my $h, '<:raw', $file or die "cannot read the report $file\n";
    my @lines = <$h>; close $h;
    my %t = map { $_->[0] => verdict_of($_) } @$C;
    my %row = map { $_->[0] => $_ } @$C;
    my $g_conf = num_keys(map { $row{$_}[3], $row{$_}[4] } grep { $t{$_} eq 'confirmed' } keys %t);
    my $g_all = num_keys(map { $row{$_}[3], $row{$_}[4] } grep { $t{$_} eq 'confirmed' || $t{$_} eq 'unvetted' } keys %t);
    my ($zone, @problem, %cited) = ('body');
    my $n = 0;
    for my $l (@lines) {
        $n++;
        if ($l =~ /^\s{0,3}#{1,6}\s*(.*)/) {
            my $hd = $1;
            # the zone says where a claim id may sit: the body carries the findings, the sources section lists the
            # evidence each source supports, and the limitations and the appendix hold what was not verified
            $zone = $hd =~ /\xE9\x99\x84\xE5\xBD\x95|appendix/i ? 'appendix'
                  : $hd =~ /\xE5\xB1\x80\xE9\x99\x90|limitation/i ? 'limits'
                  : $hd =~ /\xE6\x9D\xA5\xE6\xBA\x90|sources?\b/i ? 'sources' : 'body';
        }
        my $marked = $l =~ /旁证|未核验|unvetted/i; # a line that says it rests on an unvoted supporting claim
        my %line_ids; # the ledger claims this line names: a number with a unit on it has to come from one of them
        while ($l =~ /(?<![A-Za-z0-9])(c\d{2,})(?![A-Za-z0-9])/g) {
            my $id = $1;
            $line_ids{$id} = 1 if exists $t{$id};
            unless (exists $t{$id}) { push @problem, [$n, "claim $id is not in the ledger"]; next }
            $cited{$id} = 1 if $zone eq 'body' && $t{$id} eq 'confirmed';
            if ($t{$id} eq 'open') { push @problem, [$n, "claim $id has no verdict yet: an open claim is written nowhere in the report"] }
            elsif ($t{$id} eq 'unvetted') { # a supporting claim, or a central one beyond the claim budget: neither was voted
                my $what = $row{$id}[2] eq 'central' ? 'beyond the claim budget' : $row{$id}[2] eq 'clause' ? 'a clause whose source is not primary or whose quote is unchecked' : 'a supporting claim';
                push @problem, [$n, "claim $id is $what, not voted: cite it only as 旁证 on a line marked 未核验, outside the appendix"] unless $zone eq 'sources' || ($marked && $zone ne 'appendix');
            }
            elsif ($t{$id} eq 'refuted' && $zone ne 'appendix') { push @problem, [$n, "claim $id was refuted: it belongs in the appendix of refuted claims only"] }
            # nobody could check it, which is not the same as a refutation: such a claim may sit in the limitations
            # and in the appendix, but neither among the findings nor in the sources section, where the ids are the
            # report's own evidence
            elsif ($t{$id} eq 'unverifiable' && $zone ne 'limits' && $zone ne 'appendix') { push @problem, [$n, "claim $id is unverifiable (no verifier could check it): it belongs in the limitations, not among the findings"] }
        }
        next if $zone eq 'appendix' || $zone eq 'sources' || $l =~ /\xE6\x8E\xA8\xE6\x96\xAD|inferred/i; # the numbers: appendix, source titles and lines marked as inference are exempt
        my $bound = %line_ids ? num_keys(map { $row{$_}[3], $row{$_}[4] } keys %line_ids) : undef;
        while ($l =~ /($NUMTOK)/g) {
            my $tok = $1; my $k = num_key($tok);
            if (!($marked ? $g_all : $g_conf)->{$k}) {
                push @problem, [$n, "\"$tok\" is not spelled in any confirmed claim or quote: use the ledger's own number, or mark the line as an inference (推断)"];
            } elsif ($bound && !$bound->{$k}) {
                push @problem, [$n, "\"$tok\" is not in the claim or quote of " . join(', ', sort keys %line_ids) . ", the claim(s) this line cites: put the number on the line of the claim that has it, or mark the line as an inference (推断)"];
            }
        }
    }
    my $conf = grep { $_ eq 'confirmed' } values %t;
    push @problem, [0, "the body cites no confirmed claim: each finding carries the id of the claim it rests on, like [c07]"] if $conf && !%cited;
    print join("\t", 'problem', @$_), "\n" for @problem;
    my @unchecked = sort grep { $cited{$_} && ($row{$_}[5] || 'unchecked') ne 'ok' } keys %cited;
    print "note\tthe quotes of cited claim(s) @unchecked could not be checked against their pages: say so in the limitations\n" if @unchecked;
    my $self_n = scalar(grep { $cited{$_->[0]} && voter_of($_) eq 'self' } @$V);
    print "note\t$self_n vote(s) on cited claims were cast by the driver itself, not by independent verifiers: say so in the limitations\n" if $self_n;
    my $un_n = scalar(grep { $cited{$_->[0]} && voter_of($_) eq 'unattested' } @$V);
    print "note\t$un_n vote(s) on cited claims are unattested (no RESEARCH_VOTER=self and no dispatch id): they are not proof of independent verification; say so in the limitations\n" if $un_n;
    print "cited\t" . scalar(keys %cited) . "\n";
    exit(@problem ? 1 : 0);
}
if ($sub eq 'next_step') { # what a new session does next, from the counts alone
    my %live = map { $_->[0] => 1 } grep { ($_->[6] // 'active') eq 'active' } @$S;
    my %fetched = map { $_->[0] => 1 } @$F;
    my $pending = scalar(grep { $live{$_} && !$fetched{$_} } keys %live);
    my $open = grep { (tally($_->[0]))[2] eq 'open' } verify_list();
    if (!@$A) { print "step\tangles: add " . ($PROFILE eq 'light' ? '2 or 3' : '3 to 6') . " search angles (research_ctl.sh angle add)\n" }
    elsif ($pending) { print "step\tfetch: $pending source(s) not fetched yet (WebFetch, then research_ctl.sh source fetch, then claim add)\n" }
    elsif (!@$C) { print "step\tsearch: no claim yet, search more angles and fetch sources\n" }
    elsif ($open) { print "step\tverify: $open claim(s) on the list have no verdict (research_ctl.sh verify open)\n" }
    elsif ($PROFILE eq 'light') { print "step\tdone: every claim has a verdict; a light run needs no report, research_ctl.sh export-refs hands the confirmed ones on\n" }
    else { print "step\treport: every claim has a verdict, write the report from the confirmed ones\n" }
    exit 0;
}
die "unknown subcommand '$sub'\n";
