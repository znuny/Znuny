# --
# Copyright (C) 2001-2021 OTRS AG, https://otrs.com/
# Copyright (C) 2021 Znuny GmbH, https://znuny.org/
# --
# This software comes with ABSOLUTELY NO WARRANTY. For details, see
# the enclosed file COPYING for license information (GPL). If you
# did not receive this file, see https://www.gnu.org/licenses/gpl-3.0.txt.
# --
## nofilter(TidyAll::Plugin::Znuny::CodeStyle::STDERRCheck)

package Kernel::System::Encode;

use strict;
use warnings;
use utf8;

use Encode;
use Encode::Locale;
use IO::Interactive qw(is_interactive);
use Try::Tiny;

use Kernel::System::VariableCheck qw(:all);

our %ObjectManagerFlags = (
    IsSingleton => 1,
);

our @ObjectDependencies = (
    'Kernel::System::Log',
);

=encoding utf8

=head1 NAME

Kernel::System::Encode - character encodings

=head1 DESCRIPTION

This module will use Perl's Encode module (Perl 5.8.0 or higher is required).

=head1 PUBLIC INTERFACE

=head2 new()

Don't use the constructor directly, use the ObjectManager instead:

    my $EncodeObject = $Kernel::OM->Get('Kernel::System::Encode');

=cut

sub new {
    my ( $Type, %Param ) = @_;

    # allocate new hash for object
    my $Self = {};
    bless( $Self, $Type );

    # 0=off; 1=on;
    $Self->{Debug} = 0;

    # use "locale" as an arg to encode/decode
    @ARGV = map { decode( locale => $_, 1 ) } @ARGV;    ## no critic

    # check if the encodeobject is used from the command line
    # if so, we need to decode @ARGV
    if ( !is_interactive() ) {

        # encode STDOUT and STDERR
        $Self->ConfigureOutputFileHandle( FileHandle => \*STDOUT );
        $Self->ConfigureOutputFileHandle( FileHandle => \*STDERR );
    }
    else {

        if ( is_interactive(*STDOUT) ) {
            binmode STDOUT, ":encoding(console_out)";
        }
        if ( is_interactive(*STDERR) ) {
            binmode STDERR, ":encoding(console_out)";
        }
    }

    return $Self;
}

=head2 Convert()

Convert a string from one charset to another charset.

    my $utf8 = $EncodeObject->Convert(
        Text => $iso_8859_1_string,
        From => 'iso-8859-1',
        To   => 'utf-8',
    );

    my $iso_8859_1 = $EncodeObject->Convert(
        Text => $utf-8_string,
        From => 'utf-8',
        To   => 'iso-8859-1',
    );

There is also a Force =E<gt> 1 option if you need to force the
already converted string. And Check =E<gt> 1 if the string result
should be checked to be a valid string (e. g. valid utf-8 string).

Note: the Check parameter is broken for conversions to something
other than UTF-8; don't use it.

=cut

{
    # this is a workaround for following bug in Encode::HanExtra
    # https://rt.cpan.org/Public/Bug/Display.html?id=71720
    # distributed charsets by Encode::HanExtra
    # http://search.cpan.org/~jhi/perl-5.8.1/ext/Encode/lib/Encode/Supported.pod
    my %AdditionalChineseCharsets = (
        'big5ext'  => 1,
        'big5plus' => 1,
        'cccii'    => 1,
        'euc-tw'   => 1,
        'gb18030'  => 1,
    );

    sub Convert {
        my ( $Self, %Param ) = @_;

        # return if no text is given
        return    if !defined $Param{Text};
        return '' if $Param{Text} eq '';

        # check needed stuff
        for my $Needed (qw(From To)) {
            if ( !defined $Param{$Needed} ) {
                print STDERR "Need $Needed!\n";
                return;
            }
        }

        # utf8 cleanup
        for my $Key (qw(From To)) {
            $Param{$Key} = lc $Param{$Key};
            if ( $Param{$Key} eq 'utf8' ) {
                $Param{$Key} = 'utf-8';
            }
        }

        # if no encode is needed
        if ( $Param{From} eq $Param{To} ) {

            # set utf-8 flag
            if ( $Param{To} eq 'utf-8' ) {
                Encode::_utf8_on( $Param{Text} );
            }

            # check if string is valid utf-8
            if ( $Param{Check} && !eval { Encode::is_utf8( $Param{Text}, 1 ) } ) {
                Encode::_utf8_off( $Param{Text} );

                # strip invalid chars / 0 = will put a substitution character in
                # place of a malformed character
                eval { Encode::from_to( $Param{Text}, $Param{From}, $Param{To}, 0 ) };

                # set utf-8 flag
                Encode::_utf8_on( $Param{Text} );

                # return new string
                return $Param{Text};
            }

            # return text
            return $Param{Text};
        }

        # encode is needed
        if ( $Param{Force} ) {
            Encode::_utf8_off( $Param{Text} );
        }

        # check if one of the Encode::HanExtra charsets occurs
        if ( $AdditionalChineseCharsets{ $Param{From} } ) {

            # require module, print error if module was not found
            if ( !eval { require Encode::HanExtra } ) {
                print STDERR
                    "Charset '$Param{From}' requires Encode::HanExtra, which is not installed!\n";
            }
        }

        # check if encoding exists
        if ( !Encode::resolve_alias( $Param{From} ) ) {
            my $Fallback = 'iso-8859-1';
            print STDERR "Not supported charset '$Param{From}', fallback to '$Fallback'!\n";
            $Param{From} = $Fallback;
        }

        # set check for "Handling Malformed Data", for more info see "perldoc Encode -> CHECK"

        # 1 = methods will die on error immediately with an error
        # 0 = will put a substitution character in place of a malformed character
        my $Check = $Param{Force} ? 0 : 1;

        # convert string
        if ( !eval { Encode::from_to( $Param{Text}, $Param{From}, $Param{To}, $Check ) } ) {

            # truncate text for error messages
            my $TruncatedText = $Param{Text};
            if ( length($TruncatedText) > 65 ) {
                $TruncatedText = substr( $TruncatedText, 0, 65 ) . '[...]';
            }

            print STDERR "Charset encode '$Param{From}' -=> '$Param{To}' ($TruncatedText)"
                . " not supported!\n";

            # strip invalid chars / 0 = will put a substitution character in place of
            # a malformed character
            eval { Encode::from_to( $Param{Text}, $Param{From}, $Param{To}, 0 ) };

            # set utf-8 flag
            if ( $Param{To} eq 'utf-8' ) {
                Encode::_utf8_on( $Param{Text} );
            }

            return $Param{Text};
        }

        # set utf-8 flag
        if ( $Param{To} eq 'utf-8' ) {
            Encode::_utf8_on( $Param{Text} );
        }

        # output debug message
        if ( $Self->{Debug} ) {
            print STDERR "Charset encode '$Param{From}' -=> '$Param{To}' ($Param{Text})!\n";
        }

        return $Param{Text};
    }

=head2 Convert2CharsetInternal()

Convert given charset into the internal used charset (utf-8).
Should be used on all I/O interfaces.

Conversion of UTF-8 byte strings always happens in strict mode,
so surrogate pairs, high Unicode code points and invalid sequences
are always replaced with U+FFFD (REPLACEMENT CHARACTER). The previously supported
arguments C<Check> and C<Force> are silently ignored since Znuny 7.3.2.

    my $String = $EncodeObject->Convert2CharsetInternal(
        Text => $String,
        From => $SourceCharset,
    );

=cut

    my %CharsetAlias = (
        'utf8'         => 'UTF-8',
        'utf-8'        => 'UTF-8',
        'utf-8-strict' => 'UTF-8',
    );

    sub Convert2CharsetInternal {
        my ( $Self, %Param ) = @_;
        my $Text = $Param{Text} // return;
        return '' if !length $Text;

        my $From = $Param{From};
        if ( !defined $From ) {
            $Kernel::OM->Get('Kernel::System::Log')->Error("Need From!");
            return;
        }
        $From = lc $From;
        $From = $CharsetAlias{$From} // $From;    # replace with alias only if defined
        if ( Encode::is_utf8($Text) ) {
            if ( $From eq 'UTF-8' ) {

                # If the input is a character string already, first decode it.
                # If there are no errors, this is just a validation step and
                # a flag getting cleared, no actual bytes are converted.
                $Text = Encode::encode( 'UTF-8', $Text );
            }
            else {
                # If the text is marked UTF-8 and actually all ASCII, just ignore it
                # and turn the utf-8 flag off. Otherwise, emit a notice.
                Encode::_utf8_off($Text);
                if ( $Text =~ /[^\x{00}-\x{7f}]/ ) {
                    my $TruncatedText = substr( $Text, 0, 65 ) . '[...]';
                    $Kernel::OM->Get('Kernel::System::Log')->Notice(
                        "Trying to decode a character string as $From, this is probably a bug: $TruncatedText"
                    );
                }
            }
        }

        # Decode to character string. Wrapped in eval because unsupported
        # charsets may make it die no matter what CHECK says.
        my $Decoded = eval {
            Encode::decode( $From, $Text );
        };

        # If the result is defined, it definitely worked. If not, it may be either an
        # unsupported charset or an encoding problem for UTF-8.
        return $Decoded if defined $Decoded;

        # Something went wrong, check if we need extra Han charsets
        if ( $AdditionalChineseCharsets{$From} && !$INC{'Encode/HanExtra.pm'} ) {
            if ( eval { require Encode::HanExtra } ) {

                # No eval, this charset is definitely supported by Encode::HanExtra
                my $Decoded = Encode::decode( $From, $Text );
                return $Decoded if defined $Decoded;

                # This should not happen.
                $Kernel::OM->Get('Kernel::System::Log')->Error(
                    "Failed to decode $From text using Encode::HanExtra; fallback ISO decoding will probably produce mojibake."
                );
            }
            else {
                $Kernel::OM->Get('Kernel::System::Log')
                    ->Notice("Charset '$From' requires Encode::HanExtra which is not installed!");
            }
        }

        # Last resort: decode as ISO-8859-15. No eval because that can't die.
        $Kernel::OM->Get('Kernel::System::Log')
            ->Notice("Charset '$From' is not supported, falling back to 'ISO-8859-15'!");
        return Encode::decode( 'iso-8859-15', $Text );
    }
}

=head2 EncodeInput()

By default, this function assumes incoming bytes to be well-formed UTF-8 and
will set the utf8 flag to make Perl treat it as such. This Should be used on
all I/O interfaces if and only if (see the warning in L<Encoding/_utf8_on>!)
data is already utf-8. It modifies the scalar or array referenced by its
C<$What> parameter in place!

    $EncodeObject->EncodeInput( \$String );
    $EncodeObject->EncodeInput( \@Array );

If there is a possibility that strings may not be UTF-8, simply setting the
UTF-8 flag will probably lead to crashes down the road. In this case, set the
C<$Safe> argument to a true value to make the function use L<Encode/decode>.
This is a bit slower and will produce mojibake if the input is
I<decoded> UTF-8 already but will always yield I<safe> results.

There are four possible values for C<$Safe>:

=over 4

=item C<undef>: Backwards-compatible behavior—don't use any safety measures, just
turn on the UTF-8 flag and call it a day.

=item C<1>: A simple 1 will decode UTF-8 and replace malformed sequences with an
escape code and the hex byte values e.g. C<\x{0d}>

=item A coderef will be passed to L<Encode/decode> to format your own
replacement codes

=item Anything else will be interpreted as the name of an alternative charset
that should be tried in case UTF-8 decoding fails, falling back to the
C<\x{XX}> escapes as a last resort.

=back

=cut

sub EncodeInput {
    my ( $Self, $What, $Safe ) = @_;

    return if !defined $What;

    my $Decoder;
    if ( defined $Safe ) {
        if ( ref $Safe eq 'CODE' ) {
            $Decoder = sub {
                return decode( "UTF-8", shift, $Safe );
            };
        }
        elsif ( $Safe eq '1' ) {
            $Decoder = sub {
                return decode( "UTF-8", shift, sub { sprintf "\\x{%02x}", shift } );
            };
        }
        else {
            $Decoder = sub {
                my ($Text) = @_;
                return try {
                    no strict 'subs';    ## no critic(ProhibitNoStrict)
                    decode( "UTF-8", $Text, Encode::FB_CROAK );
                }
                catch {
                    decode( $Safe, $Text, sub { sprintf "\\x{%02x}", shift } );
                };
            };
        }
    }
    else {
        $Decoder = sub {
            my ($Text) = @_;
            Encode::_utf8_on($Text);
            return $Text;
        };
    }

    if ( ref $What eq 'SCALAR' ) {
        return $What if !defined $$What;
        $$What = $Decoder->($$What);
    }

    if ( ref $What eq 'ARRAY' ) {
        for my $Row ( grep {defined} @$What ) {
            $Row = $Decoder->($Row);
        }
        return $What;
    }

    return $What;
}

=head2 EncodeOutput()

Convert utf-8 to a sequence of bytes. All possible characters have
a UTF-8 representation so this function cannot fail.

This should be used in for output of utf-8 chars.

    $EncodeObject->EncodeOutput( \$String );

    $EncodeObject->EncodeOutput( \@Array );

=cut

sub EncodeOutput {
    my ( $Self, $What ) = @_;

    if ( ref $What eq 'SCALAR' ) {
        return $What if !defined ${$What};
        return $What if !Encode::is_utf8( ${$What} );
        ${$What} = Encode::encode_utf8( ${$What} );
        return $What;
    }

    if ( ref $What eq 'ARRAY' ) {

        ROW:
        for my $Row ( @{$What} ) {
            next ROW if !defined $Row;
            next ROW if !Encode::is_utf8( ${$Row} );
            ${$Row} = Encode::encode_utf8( ${$Row} );
        }
        return $What;
    }

    return $What if !Encode::is_utf8( \$What );
    Encode::encode_utf8( \$What );
    return $What;
}

=head2 ConfigureOutputFileHandle()

switch output file handle to utf-8 output.

    $EncodeObject->ConfigureOutputFileHandle( FileHandle => \*STDOUT );

=cut

sub ConfigureOutputFileHandle {
    my ( $Self, %Param ) = @_;

    return if !defined $Param{FileHandle};
    return if ref $Param{FileHandle} ne 'GLOB';

    # http://www.perlmonks.org/?node_id=644786
    binmode( $Param{FileHandle}, ':utf8' );    ## no critic

    return 1;
}

=head2 EncodingIsAsciiSuperset()

Checks if an encoding is a super-set of ASCII, that is, encodes the
codepoints from 0 to 127 the same way as ASCII.

    my $IsSuperset = $EncodeObject->EncodingIsAsciiSuperset(
        Encoding    => 'UTF-8',
    );

=cut

{
    my %Cache;

    sub EncodingIsAsciiSuperset {
        my ( $Self, %Param ) = @_;
        my $Encoding = $Param{Encoding};

        if ( !defined $Encoding ) {
            print STDERR "Need Encoding!\n";
            return;
        }
        return $Cache{$Encoding} if exists $Cache{$Encoding};

        if ( !defined Encode::find_encoding($Encoding) ) {
            print STDERR "Unsupported Encoding $Encoding!\n";
            $Cache{$Encoding} = undef;
            return;
        }
        my $Test = join '', map {chr} 0 .. 127;
        return $Cache{$Encoding} = Encode::encode( $Encoding, $Test ) eq $Test;
    }
}

=head2 FindAsciiSupersetEncoding()

From a list of character encodings, returns the first that
is a super-set of ASCII. If none matches, C<ASCII> is returned.

    my $Encoding = $EncodeObject->FindAsciiSupersetEncoding(
        Encodings   => [ 'UTF-16LE', 'UTF-8' ],
    );

=cut

sub FindAsciiSupersetEncoding {
    my ( $Self, %Param ) = @_;
    if ( !defined $Param{Encodings} ) {
        print STDERR "Need Encodings!\n";
        return;
    }
    ENCODING:
    for my $Encoding ( @{ $Param{Encodings} } ) {
        next ENCODING if !$Encoding;
        if ( $Self->EncodingIsAsciiSuperset( Encoding => $Encoding ) ) {
            return $Encoding;
        }
    }
    return 'ASCII';
}

=head2 RemoveUTF8BOM()

Removes UTF-8 BOM (if present) from start of given string.

    my $StringWithoutBOM = $EncodeObject->RemoveUTF8BOM(
        String => '<BOM>....',
    );

    Returns given string without BOM.

=cut

sub RemoveUTF8BOM {
    my ( $Self, %Param ) = @_;

    my $LogObject = $Kernel::OM->Get('Kernel::System::Log');

    if ( !IsStringWithData( $Param{String} ) ) {
        $LogObject->Log(
            Priority => 'error',
            Message  => "Parameter 'String' needs to be a string with data.",
        );
        return;
    }

    ( my $String = $Param{String} ) =~ s{\A\xef\xbb\xbf}{};

    return $String;
}

1;

=head1 TERMS AND CONDITIONS

This software is part of the OTRS project (L<https://otrs.org/>).

This software comes with ABSOLUTELY NO WARRANTY. For details, see
the enclosed file COPYING for license information (GPL). If you
did not receive this file, see L<https://www.gnu.org/licenses/gpl-3.0.txt>.

=cut
