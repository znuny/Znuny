# --
# Copyright (C) 2001-2021 OTRS AG, https://otrs.com/
# Copyright (C) 2021 Znuny GmbH, https://znuny.org/
# --
# This software comes with ABSOLUTELY NO WARRANTY. For details, see
# the enclosed file COPYING for license information (GPL). If you
# did not receive this file, see https://www.gnu.org/licenses/gpl-3.0.txt.
# --

## no critic (RequireExplicitPackage)
use strict;
use warnings;
use utf8;
use File::Path;

use vars (qw($Self));

my $ValidObject    = $Kernel::OM->Get('Kernel::System::Valid');
my $HelperObject   = $Kernel::OM->Get('Kernel::System::UnitTest::Helper');
my $FileTempObject = $Kernel::OM->Get('Kernel::System::FileTemp');
my $MainObject     = $Kernel::OM->Get('Kernel::System::Main');

$Self->False(
    $ValidObject->can('AutoLoadTest'),
    'Valid object has no method AutoLoadTest by default.',
);

$HelperObject->ConfigSettingChange(
    Valid => 1,
    Key   => 'AutoloadPerlPackages###1000-Test',
    Value => ['Kernel::Autoload::Test'],
);

# Recreate config object, which calls the autoload.
$Kernel::OM->ObjectsDiscard( Objects => ['Kernel::Config'] );
$Kernel::OM->Get('Kernel::Config');

$Self->Is(
    $Kernel::OM->Get('Kernel::System::Valid')->AutoloadTest(),
    1,
    "Autoload correctly added a new function to Kernel::System::Valid",
);

my $Package     = 'UnitTestCompileFail' . $HelperObject->GetRandomNumber();
my $FullPackage = "Kernel::Autoload::$Package";
my $TempDir     = $FileTempObject->TempDir();
my $ModPath     = "$TempDir/Kernel/Autoload";
File::Path::make_path($ModPath);

my $Broken = <<"END";
package $FullPackage;
use strict;
use warnings;
this is not valid perl;
1;
END
$MainObject->FileWrite(
    Directory => $ModPath,
    Filename  => "$Package.pm",
    Content   => \$Broken,
);

$HelperObject->ConfigSettingChange(
    Valid => 1,
    Key   => 'AutoloadPerlPackages###1000-Broken',
    Value => [$FullPackage],
);
$Kernel::OM->ObjectsDiscard( Objects => ['Kernel::Config'] );
{
    local @INC = ( $TempDir, @INC );
    my $ErrorOutput = '';
    {
        local *STDERR;
        open STDERR, '>:encoding(UTF-8)', \$ErrorOutput;

        # This will implictly also execute function AutoloadPerlPackages.
        $Kernel::OM->Get('Kernel::Config');
    }

    $Self->True(

        # The sub call provides list context, so if there is *no* match, =~ produces an empty list.
        # causing the test name to be taken for the value to test and a confusing
        # "Error: test name was not provided." message.
        scalar $ErrorOutput =~ m{Error loading Autoload package \Q$FullPackage\E},
        'Compile failure of an autoload package is reported',
    );
    $Self->True(
        $ErrorOutput =~ m{Can't locate object method "valid" via package "perl"}
            && $ErrorOutput =~ m{Compilation failed in require},
        'Original compiler diagnostic is preserved',
    );
}

# In case you'd like to add more tests below, revert the change
#$HelperObject->ConfigSettingChange(
#    Valid => 0,
#    Key   => 'AutoloadPerlPackages###1000-Broken',
#    Value => ['Kernel::Autoload::SomeModule'],
#);

1;
