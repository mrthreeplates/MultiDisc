# MultiDisc Plugin for Lyrion Music Server
# Copyright (C) George Hines 2014-2026

# This file is part of MultiDisc.
#
# MultiDisc is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
#
# MultiDisc is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with MultiDisc; if not, write to the Free Software
# Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA  02110-1301  USA

package Plugins::MultiDisc::Plugin;

use strict;
use warnings;

# Inherit standard Lyrion/LMS plugin lifecycle methods (initPlugin, getDisplayName, etc.).
use base qw(Slim::Plugin::Base);

use Slim::Utils::Log;
use Slim::Utils::Prefs;

# Load the web settings UI module only in the main server process when the web UI is active.
# The standalone scanner process sets main::WEBUI to false.
if ( main::WEBUI ) {
	require Plugins::MultiDisc::Settings;
}

# Register the 'plugin.multidisc' logging category so debug output can be toggled
# in Settings -> Advanced -> Logging without flooding normal production logs.
my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.multidisc',
	defaultLevel => 'ERROR',
	description  => 'PLUGIN_MULTI_DISC',
});

# Bind $prefs to the 'plugin.multidisc' namespace (stored in plugin/multidisc.prefs).
my $prefs = preferences('plugin.multidisc');

my $DEFAULT_DISC_PATTERN = '(?:CD|disc)(?!-?RW?\b)';

# Populate default preference values only if they do not already exist on disk.
$prefs->init({
	set_suffix    => ' - boxset',            # Suffix appended to unified multi-disc album titles
	set_name      => 'SETNAME',              # Marker in COMMENT used to manually override ALBUM
	original_name => 'Original album name:', # Prefix label when recording original title in COMMENT
	disc_pattern  => $DEFAULT_DISC_PATTERN,  # Regex matching disc/CD keywords before the disc number
	ignore_tag    => 'NOMULTIDISC',          # Marker in COMMENT that disables MultiDisc for a track
});

# Cache the compiled regex keyed by its source string so we only compile once per scan.
my ($cachedPatternRaw, $cachedKeywordRe);

# Compile the user-configured disc keyword regex safely, falling back to the built-in default
# if the user saved an invalid regular expression.
sub _compileKeywordRegex {
	my $raw = $prefs->get('disc_pattern');
	$raw = $DEFAULT_DISC_PATTERN unless defined $raw && $raw =~ /\S/;

	if ( !defined $cachedKeywordRe || !defined $cachedPatternRaw || $cachedPatternRaw ne $raw ) {
		my $compiled = eval { qr/(?:$raw)/i };
		if ( $@ || !defined $compiled ) {
			$log->error("Invalid disc_pattern regex '$raw' ($@); falling back to default '$DEFAULT_DISC_PATTERN'");
			$compiled = qr/(?:$DEFAULT_DISC_PATTERN)/i;
		}
		$cachedPatternRaw = $raw;
		$cachedKeywordRe  = $compiled;
	}

	return $cachedKeywordRe;
}

# Called by Lyrion's PluginManager when the main server starts up.
sub initPlugin {
	my $class = shift;

	$class->SUPER::initPlugin();

	if ( main::WEBUI ) {
		Plugins::MultiDisc::Settings->new;
	}
}

# Return the localization key from strings.txt used as the plugin's display name.
sub getDisplayName {
	return 'PLUGIN_MULTI_DISC';
}

# Return the index of the first unmatched closing bracket ')', ']', or '}' in $s
# while respecting nested balanced pairs such as "Live (1975))". Returns -1 if none exists.
sub _firstUnmatchedClosePos {
	my $s = shift;
	my $depth = 0;
	my @chars = split //, $s;

	for ( my $i = 0; $i <= $#chars; $i++ ) {
		if ( $chars[$i] eq '(' || $chars[$i] eq '[' || $chars[$i] eq '{' ) {
			$depth++;
		}
		elsif ( $chars[$i] eq ')' || $chars[$i] eq ']' || $chars[$i] eq '}' ) {
			return $i if $depth == 0;
			$depth--;
		}
	}

	return -1;
}

# Strip matching, mismatched, or typo brackets that got split across the disc marker:
#   - Standard / nested split brackets: "(For All Time - Disc 1) Time Out", "Guilty ([Disc 1] - Studio)"
#   - Preserves balanced brackets inside subtitles: "Album (Disc 1 - Live (1975))" -> "Live (1975)"
#   - Mismatched or flipped bracket typos: "(disc 2}", "[disc 2["
#   - Dangling unclosed opener with no closer: "... (Collector's Edition, Disc 15"
sub _stripSplitBrackets {
	my ($prefix, $suffix) = @_;

	# Locate the rightmost opening bracket '(', '[', or '{' in $prefix that has no closing
	# bracket after it in $prefix, and strip it on each pass.
	while ( $prefix =~ s/[\(\[\{]([^\(\[\{\)\]\}]*)$/$1/ ) {
		# Prefer stripping the first depth-0 closing bracket in $suffix so balanced inner
		# parentheses like "(1975)" are left untouched.
		my $closePos = _firstUnmatchedClosePos($suffix);
		if ( $closePos >= 0 ) {
			substr($suffix, $closePos, 1) = '';
		}
		# Handle a lone flipped opener typo in $suffix such as "[disc 2[".
		elsif ( $suffix =~ /^\s*[\(\[\{]\s*$/ ) {
			$suffix = '';
		}
		# Otherwise $prefix had a single unclosed opener with no closer in $suffix; stop here.
		else {
			last;
		}
	}

	return ($prefix, $suffix);
}

# Normalize an extracted album title or disc subtitle segment by removing empty brackets,
# dangling leading/trailing separators, and redundant whitespace.
sub _cleanSegment {
	my $s = shift // '';

	$s =~ s/[\(\[\{]\s*[\)\]\}]//g;        # Remove empty bracket pairs like "()" or "[]"
	$s =~ s/^\s+//;                        # Trim leading whitespace
	$s =~ s/\s+$//;                        # Trim trailing whitespace
	$s =~ s/^[,\-–—_:;\/]+\s*//;           # Strip leading dangling punctuation
	$s =~ s/\s*[,\-–—_:;\/]+\s*$//;        # Strip trailing dangling punctuation
	$s =~ s/\s{2,}/ /g;                    # Collapse multiple spaces into one
	$s =~ s/^\s+|\s+$//g;                  # Final whitespace trim

	return $s;
}

# Flatten Lyrion's COMMENT tag into a plain string.
# Handles scalar strings, arrays of comment strings, and nested ID3v2 COMM arrays
# ([lang, desc, text]) while skipping internal iTunes technical comment frames.
sub _flattenComment {
	my $raw = shift;
	return '' unless defined $raw;

	if ( ref $raw eq 'ARRAY' ) {
		my @parts;
		for my $item ( @$raw ) {
			if ( ref $item eq 'ARRAY' ) {
				my ($desc, $text) = ($item->[1] // '', $item->[2] // '');
				next if $desc =~ /^iTun/i;
				push @parts, $text if $text =~ /\S/;
			}
			elsif ( defined $item && $item =~ /\S/ ) {
				push @parts, $item;
			}
		}
		return join('; ', @parts);
	}

	return $raw;
}

# Validate parsed disc number and optional total disc count (1..99, with total >= disc).
# Prevents 4-digit years (e.g. "CD 1998") or catalog numbers from being treated as disc numbers.
sub _validDiscRange {
	my ($num, $total) = @_;
	return 0 unless defined $num && $num >= 1 && $num <= 99;
	return 0 if defined $total && ($total < $num || $total > 99);
	return 1;
}

# Inspect a track's tag hashref during scanning and normalize multi-disc metadata in place
# before Lyrion writes track and album records to library.db.
sub checkForSet {
	my $tags = shift;
	return unless ref $tags eq 'HASH';

	# Extract ALBUM tag (unwrapping first element if Lyrion passed an array reference).
	my $album = $tags->{'ALBUM'};
	$album = $album->[0] if ref $album eq 'ARRAY';
	return unless defined $album && length $album;

	# Flatten COMMENT early so we can check for the standalone ignore marker before doing any work.
	# Neither NOMULTIDISC nor SETNAME is stripped from COMMENT.
	my $comment   = _flattenComment($tags->{'COMMENT'});
	my $ignoreTag = $prefs->get('ignore_tag') // '';
	if ( length $ignoreTag && $comment =~ /(?:^|\b)\Q$ignoreTag\E(?:\b|$)/i ) {
		main::DEBUGLOG && $log->is_debug && $log->debug(
			"Skipped '$album' due to ignore marker '$ignoreTag' in COMMENT"
		);
		return;
	}

	my $orig_album = $album;

	# Extract existing DISC tag if present (Lyrion maps DISCNUMBER / TPOS into DISC,
	# often as "1", "01", or "2/3").
	my $discnum = $tags->{'DISC'};
	$discnum    = $discnum->[0] if ref $discnum eq 'ARRAY';

	# Read current preferences dynamically so scanner runs always pick up saved UI settings.
	my $setSuffix    = $prefs->get('set_suffix') // '';
	my $setName      = $prefs->get('set_name') // '';
	my $originalName = $prefs->get('original_name') // '';
	my $keywordRe    = _compileKeywordRegex();

	# Parse leading integer from any existing DISC tag (e.g. "2/3" -> 2) so we can verify
	# that the title's disc number agrees with the file's tag before modifying ALBUM.
	my $existingDisc;
	if ( defined $discnum && $discnum =~ /^\s*(\d+)/ ) {
		$existingDisc = int($1);
	}

	# Match the configured disc keyword regex bounded by non-letters and followed by a 1-2 digit
	# number and optional "of N" or "/N" disc total. Text before the marker is the candidate
	# album title; text after the marker is the candidate disc subtitle.
	if ( (!defined $discnum || $discnum eq '' || defined $existingDisc) &&
			$album =~ m{
				^(.*?)                                      # $1: candidate album title before marker
				(?:^|(?<=[^a-zA-Z]))                        # must not be mid-word (e.g. "Discography")
				(                                           # $2: full matched disc token
					$keywordRe                              # configured keyword regex (default CD or disc)
					[\#\.\-_\s]*                            # optional separator characters
					(\d{1,2})                               # $3: disc number (1..99)
					(?:\s*(?:of|\/)\s*(\d{1,2}))?           # $4: optional total discs ("of N" or "/N")
				)
				(?![a-zA-Z0-9])                             # must not be immediately followed by letter or digit
				(.*)$                                       # $5: candidate disc subtitle after marker
			}xi ) {
		my $rawPrefix = $1;
		my $discpat   = $2;
		my $parsedNum = int($3);
		my $disctotal = defined $4 ? int($4) : undef;
		my $rawSuffix = $5;

		# Proceed only if disc numbers are in range AND either DISC was unset or matches $parsedNum.
		if ( _validDiscRange($parsedNum, $disctotal) && (!defined $existingDisc || $existingDisc == $parsedNum) ) {
			my ($prefixPart, $suffixPart) = _stripSplitBrackets($rawPrefix, $rawSuffix);
			my $cleanAlbum = _cleanSegment($prefixPart);

			# Abort if no album title precedes the disc marker (e.g. "cd1" or "cd1: Today!")
			# so albums are never given an empty name.
			if ( length $cleanAlbum ) {
				my $subtitle = _cleanSegment($suffixPart);

				$cleanAlbum .= $setSuffix if $setSuffix ne '';
				$tags->{'ALBUM'} = $cleanAlbum;

				# Populate DISC / DISCC only when not already set on the track.
				if ( !defined $existingDisc ) {
					$tags->{'DISC'}  = $parsedNum;
					$tags->{'DISCC'} = $disctotal if defined $disctotal;
				}
				# Backfill DISCC if DISC was a plain integer (not "1/3") and DISCC was blank.
				elsif ( defined $disctotal && $discnum !~ m{/} && (!defined $tags->{'DISCC'} || $tags->{'DISCC'} eq '') ) {
					$tags->{'DISCC'} = $disctotal;
				}

				# Store extracted subtitle in DISCSUBTITLE unless the file already has one.
				if ( length $subtitle && (!defined $tags->{'DISCSUBTITLE'} || $tags->{'DISCSUBTITLE'} eq '') ) {
					$tags->{'DISCSUBTITLE'} = $subtitle;
				}

				main::DEBUGLOG && $log->is_debug && $log->debug(
					sprintf("Matched '%s' -> ALBUM='%s', DISC=%s%s%s",
						$orig_album,
						$tags->{'ALBUM'},
						$tags->{'DISC'},
						defined $tags->{'DISCC'} ? ", DISCC=$tags->{'DISCC'}" : '',
						defined $tags->{'DISCSUBTITLE'} ? ", DISCSUBTITLE='$tags->{'DISCSUBTITLE'}'" : '')
				);
			}
			else {
				main::DEBUGLOG && $log->is_debug && $log->debug(
					"Skipped '$orig_album' because no album title precedes '$discpat'"
				);
			}
		}
	}

	# Manual album-name override via COMMENT tag:
	# Supports quoted multi-word titles (SETNAME "At The Blue Note") or unquoted text up to
	# end-of-line or ';'. Leaves the SETNAME directive intact in $comment.
	if ( length $comment && $setName ne '' ) {
		if ( $comment =~ /(?:^|\b)\Q$setName\E\s+"([^"]+)"/i
		  || $comment =~ /(?:^|\b)\Q$setName\E\s+([^\r\n;]+)/i ) {
			my $override = $1;
			$override =~ s/^\s+|\s+$//g;
			$tags->{'ALBUM'} = $override if length $override;
		}
	}

	# Record the original album title in COMMENT whenever ALBUM was modified,
	# guarded by index() so repeated calls on the same tag hash remain idempotent.
	if ( $originalName ne '' && $orig_album ne $tags->{'ALBUM'} && index($comment, $originalName) == -1 ) {
		$comment =~ s/\s+$//;
		$tags->{'COMMENT'} = length $comment
			? "$comment $originalName $orig_album"
			: "$originalName $orig_album";
	}

	return;
}

1;

__END__
