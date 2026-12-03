# --
# Copyright (C) 2001-2021 OTRS AG, https://otrs.com/
# Copyright (C) 2021 Znuny GmbH, https://znuny.org/
# --
# This software comes with ABSOLUTELY NO WARRANTY. For details, see
# the enclosed file COPYING for license information (GPL). If you
# did not receive this file, see https://www.gnu.org/licenses/gpl-3.0.txt.
# --

use strict;
use warnings;
use utf8;

use vars (qw($Self));

use DBI;

my $HelperObject = $Kernel::OM->Get('Kernel::System::UnitTest::Helper');
my $ConfigObject = $Kernel::OM->Get('Kernel::Config');

# Parse the TestDatabase hash from configuration to variables. Without it, skip this test.
my $TestDatabase = $ConfigObject->Get('TestDatabase');
if ( ref $TestDatabase ne 'HASH' || !$TestDatabase->{DatabaseDSN} ) {
    $Self->False(
        0,
        'Test database could not be provided, skipping test'
    );
    return 1;
}

my ( $DBType, $DBName, $DBPort, $DBHost );
if ( $TestDatabase->{DatabaseDSN} =~ /^DBI:mysql/ ) {
    $DBType = 'mysql';
    ( $DBName, $DBHost ) = ( $TestDatabase->{DatabaseDSN} =~ /database=([^;]*);host=([^;]*);?/ );
}
elsif ( $TestDatabase->{DatabaseDSN} =~ /^DBI:Pg/ ) {
    $DBType = 'postgresql';
    ( $DBName, $DBHost ) = ( $TestDatabase->{DatabaseDSN} =~ /dbname=([^;]*);host=([^;]*);?/ );
}
elsif ( $TestDatabase->{DatabaseDSN} =~ /^DBI:Oracle/ ) {
    $DBType = 'oracle';
    ( $DBName, $DBHost, $DBPort ) = ( $TestDatabase->{DatabaseDSN} =~ /sid=(.*);host=(.*);port=(.*);/ );
}
else {
    die 'Unsupported database backend';
}

# Except for Oracle, the web installer creates the database and a database user itself (install type "CreateDB" in
#   Kernel::Modules::Installer), so the test database does not have to exist. The database user from the TestDatabase
#   settings needs the privileges to create and drop databases and users for this. Oracle can only use an existing,
#   empty database (ProvideTestDatabase() clears it).
my $CreateDatabase = $DBType eq 'mysql' || $DBType eq 'oracle' ? 0 : 1;

my $NewDBUser     = 'unittest_installer';
my $NewDBPassword = $HelperObject->GetRandomID();

if ($CreateDatabase) {

    # Names are used in SQL statements below.
    for my $Identifier ( $DBName, $NewDBUser ) {
        if ( !defined $Identifier || $Identifier !~ m{\A[A-Za-z0-9_]+\z}msx ) {
            die "Invalid database or user name in TestDatabase settings: '" . ( $Identifier // '' ) . "'";
        }
    }

    # The test database is dropped and created again, so never allow the database of the system itself.
    my $InstanceDSN = $ConfigObject->Get('DatabaseDSN') // '';
    my ($InstanceDBName) = $InstanceDSN =~ m{(?:database|dbname)=([^;]*)}msx;
    if ( $TestDatabase->{DatabaseDSN} eq $InstanceDSN || ( defined $InstanceDBName && $InstanceDBName eq $DBName ) ) {
        $Self->True(
            0,
            "TestDatabase must not be the database of the system ($DBName), skipping test"
        );
        return 1;
    }
}
else {
    # Use test database, if configured. Otherwise, skip this test. ProvideTestDatabase() will clean the test database
    #   and change database settings system-wide.
    my $Success = $HelperObject->ProvideTestDatabase();
    if ( !$Success ) {
        $Self->False(
            0,
            'Test database could not be provided, skipping test'
        );
        return 1;
    }
    $Self->True(
        $Success,
        'ProvideTestDatabase - Database cleared'
    );
}

# Connects to the database server (not to the test database, as it might not exist) as the user from the TestDatabase
#   settings.
my $AdminConnect = sub {
    my $DSN = $DBType eq 'mysql' ? "DBI:mysql:host=$DBHost" : "DBI:Pg:dbname=postgres;host=$DBHost";

    return DBI->connect(
        $DSN,
        $TestDatabase->{DatabaseUser},
        $TestDatabase->{DatabasePw},
        {
            PrintError => 0,
            RaiseError => 0
        },
    );
};

# Drops the test database and the database user which are created by the installer.
my $TestDatabaseRemove = sub {
    my $DBH = $AdminConnect->();
    return if !$DBH;

    if ( $DBType eq 'mysql' ) {
        $DBH->do("DROP DATABASE IF EXISTS `$DBName`");

        # The installer creates the user for the host the installer connects from, so drop it for all hosts.
        my $Hosts = $DBH->selectcol_arrayref( 'SELECT Host FROM mysql.user WHERE User = ?', undef, $NewDBUser ) || [];
        for my $Host ( @{$Hosts} ) {
            $DBH->do( 'DROP USER IF EXISTS ' . $DBH->quote($NewDBUser) . '@' . $DBH->quote($Host) );
        }
    }
    else {
        $DBH->do(qq{DROP DATABASE IF EXISTS "$DBName"});
        $DBH->do(qq{DROP ROLE IF EXISTS "$NewDBUser"});
    }

    $DBH->disconnect();

    return 1;
};

if ($CreateDatabase) {

    # Remove leftovers of former test runs. This also checks the connection to the database server.
    my $DBH = $AdminConnect->();
    if ( !$DBH ) {
        $Self->True(
            0,
            "Could not connect to database server $DBHost as user $TestDatabase->{DatabaseUser}: "
                . ( $DBI::errstr // '' )
        );
        return 1;
    }
    $DBH->disconnect();

    $Self->True(
        $TestDatabaseRemove->(),
        "Removed test database '$DBName' and user '$NewDBUser' (the installer creates them)"
    );
}

my $Selenium = $Kernel::OM->Get('Kernel::System::UnitTest::Selenium');

$Selenium->RunTest(
    sub {
        my $ConfigObject = $Kernel::OM->Get('Kernel::Config');
        my $MainObject   = $Kernel::OM->Get('Kernel::System::Main');
        my $DBObject;

        my $Home = $ConfigObject->Get('Home');

        # Backup original configuration and make sure secure mode is inactive so that installer can be accessed.
        #   Enforce exception handling for the whole test, and if something goes wrong, we can always restore original
        #   configuration from the backup.
        my $ConfigPmFile       = $Home . '/Kernel/Config.pm';
        my $ConfigPmFileBackup = $Home . '/Kernel/Config.pm.' . $HelperObject->GetRandomID();

        # The installer also deploys the system configuration of the freshly installed database to ZZZAAuto.pm, which
        #   would replace the cached configuration of the system the test runs on. Back it up as well.
        my $ZZZAAutoFile       = $Home . '/Kernel/Config/Files/ZZZAAuto.pm';
        my $ZZZAAutoFileBackup = $ZZZAAutoFile . '.' . $HelperObject->GetRandomID();

        eval {

            # Make a copy of original configuration file.
            system("cp $ConfigPmFile $ConfigPmFileBackup");
            $Self->True(
                -e $ConfigPmFileBackup,
                'Original configuration backed up successfully'
            ) || die;

            if ( -e $ZZZAAutoFile ) {
                system("cp -p $ZZZAAutoFile $ZZZAAutoFileBackup");
                -e $ZZZAAutoFileBackup || die "Could not back up $ZZZAAutoFile";
            }

            # Kernel::Config::Defaults loads Config.pm again after Kernel/Config/Files/*.pm, so an active SecureMode
            #   line in Config.pm always wins over additional configuration files (also for the check at the end of
            #   this test). The web installer runs in a separate process and reads Config.pm from disk, so comment
            #   out the SecureMode line in Config.pm itself. The original file is restored from the backup at the end.
            my $ConfigPmContent = $Kernel::OM->Get('Kernel::System::Main')->FileRead(
                Location => $ConfigPmFile,
                Mode     => 'utf8',
            );
            if ( ref $ConfigPmContent ) {
                my $SecureModeRemoved = ${$ConfigPmContent} =~ s{
                    ^ \h* ( \$Self->\{ ['"]? SecureMode ['"]? \} [^\n]* ) $
                }{# $1}gmx;

                if ($SecureModeRemoved) {
                    $Kernel::OM->Get('Kernel::System::Main')->FileWrite(
                        Location => $ConfigPmFile,
                        Mode     => 'utf8',
                        Content  => $ConfigPmContent,
                    ) || die "Could not write $ConfigPmFile";

                    # Kernel::Config is already compiled in this process, reload it to see the changed file.
                    delete $INC{'Kernel/Config.pm'};
                    {
                        # The "redefined" warning comes from the compile of Kernel/Config.pm itself, so filter it here.
                        local $SIG{__WARN__} = sub {
                            if ( $_[0] !~ m{Subroutine \S+ redefined}msx ) {
                                warn @_;
                            }
                        };
                        require Kernel::Config;
                    }
                }
            }

            # Turn off secure mode via additional configuration file (effective as Config.pm does not set it anymore).
            $HelperObject->ConfigSettingChange(
                Key   => 'SecureMode',
                Value => 0,
            );

            # Reload the config object.
            $Kernel::OM->ObjectsDiscard( Objects => ['Kernel::Config'] );
            $ConfigObject = $Kernel::OM->Get('Kernel::Config');

            if ( $ConfigObject->Get('SecureMode') ) {
                $Self->True(
                    0,
                    'Secure mode cannot be deactivated'
                );
                die 'Terminating test, please check if you have overridden SecureMode in Config.pm';
            }

            my $ScriptAlias = $ConfigObject->Get('ScriptAlias');

            $Selenium->VerifiedGet("${ScriptAlias}installer.pl");

            # Check if right screen was loaded.
            $Selenium->find_element( '#WebInstallerBox', 'css' );

            # Go to first step of installation (Accept license).
            $Selenium->find_element("//button[\@type='submit']")->VerifiedClick();

            # Go to second step of installation (Database Selection).
            $Selenium->find_element("//button[\@value='Accept license and continue'][\@type='submit']")
                ->VerifiedClick();

            # Set database type.
            $Selenium->InputFieldValueSet(
                Element => '#DBType',
                Value   => $DBType,
            );

            # Choose to create a new database for OTRS (Oracle: use existing database).
            if ($CreateDatabase) {
                $Selenium->find_element( '#DBInstallTypeCreateDB', 'css' )->click();
                $Selenium->WaitFor(
                    JavaScript => 'return typeof($) === "function" && $("#DBInstallTypeCreateDB:checked").length'
                );
            }
            elsif ( $DBType ne 'oracle' ) {
                $Selenium->find_element( '#DBInstallTypeUseDB', 'css' )->click();
                $Selenium->WaitFor(
                    JavaScript => 'return typeof($) === "function" && $("#DBInstallTypeUseDB:checked").length'
                );
            }

            # Go to next step of installation (Configure selected DB).
            $Selenium->find_element( '#FormDBSubmit', 'css' )->VerifiedClick();

            # Fill database params.
            $Selenium->find_element( '#DBUser',     'css' )->clear();
            $Selenium->find_element( '#DBUser',     'css' )->send_keys( $TestDatabase->{DatabaseUser} );
            $Selenium->find_element( '#DBPassword', 'css' )->clear();
            $Selenium->find_element( '#DBPassword', 'css' )->send_keys( $TestDatabase->{DatabasePw} );
            $Selenium->find_element( '#DBHost',     'css' )->clear();
            $Selenium->find_element( '#DBHost',     'css' )->send_keys($DBHost);

            if ( $DBType eq 'oracle' ) {
                $Selenium->find_element( '#DBSID',  'css' )->clear();
                $Selenium->find_element( '#DBSID',  'css' )->send_keys($DBName);
                $Selenium->find_element( '#DBPort', 'css' )->clear();
                $Selenium->find_element( '#DBPort', 'css' )->send_keys($DBPort);
            }
            elsif ( !$CreateDatabase ) {
                $Selenium->find_element( '#DBName', 'css' )->clear();
                $Selenium->find_element( '#DBName', 'css' )->send_keys($DBName);
            }

            $Selenium->WaitForjQueryEventBound(
                CSSSelector => '#ButtonCheckDB',
            );

            # The check already requires the credentials of the new database user (CreateDB), but the fields are only
            #   shown after a successful check. Set them with JavaScript before the check runs. The values are
            #   alphanumeric, so they can be inserted into the script safely.
            if ($CreateDatabase) {
                $Selenium->execute_script(
                    "\$('#ZnunyDBUser').val('$NewDBUser');"
                        . "\$('#ZnunyDBPassword').val('$NewDBPassword');"
                        . "\$('#RepeatZnunyDBPassword').val('$NewDBPassword');"
                );
            }

            $Selenium->find_element( '#ButtonCheckDB', 'css' )->click();
            $Selenium->WaitFor(
                Time       => 300,
                JavaScript => 'return typeof($) === "function" && $(".Result:visible").length === 1;'
            );

            $Self->Is(
                $Selenium->execute_script("return \$('.Result p').text().trim();"),
                'Database check successful.',
                'Database check was successful'
            );

            $Selenium->WaitFor(
                JavaScript => 'return typeof($) === "function" && !$("#FormDBSubmit").hasClass("Disabled");'
            );

            # The installer creates the database and a new database user for it. These fields are shown after the check.
            if ($CreateDatabase) {
                $Selenium->WaitFor(
                    JavaScript => 'return typeof($) === "function" && $("#ZnunyDBUser:visible").length === 1;'
                );

                for my $Field (
                    [ '#ZnunyDBUser'           => $NewDBUser ],
                    [ '#ZnunyDBPassword'       => $NewDBPassword ],
                    [ '#RepeatZnunyDBPassword' => $NewDBPassword ],
                    [ '#DBName'                => $DBName ],
                    )
                {
                    $Selenium->find_element( $Field->[0], 'css' )->clear();
                    $Selenium->find_element( $Field->[0], 'css' )->send_keys( $Field->[1] );
                }
            }

            # Go to next step of installation (Create Database).
            $Selenium->find_element( '#FormDBSubmit', 'css' )->click();
            $Selenium->WaitFor(
                Time       => 300,
                JavaScript =>
                    'return typeof($) === "function" && $(".Header h2").text().trim() === "Create Database (2/4)";'
            );

            # Verify we are on the second screen.
            $Self->Is(
                $Selenium->execute_script("return \$('.Header h2').text().trim()"),
                'Create Database (2/4)',
                'Loaded 2/4 screen'
            );

            $Self->Is(
                $Selenium->execute_script("return \$('.Result p').text().trim();"),
                'Database setup successful!',
                'Database setup was successful'
            );

            # The result page of the database creation contains only the "Next" button (no input fields).
            $Selenium->WaitFor(
                JavaScript =>
                    'return typeof($) === "function" && $("div.SaveButtons button[type=submit]").length === 1;'
            );

            # Go to next step of installation (System Settings).
            $Selenium->find_element("//button[\@type='submit']")->VerifiedClick();
            $Selenium->WaitFor(
                Time       => 300,
                JavaScript =>
                    'return typeof($) === "function" && $(".Header h2").text().trim() === "System Settings (3/4)";'
            );

            # Verify we are on the the third screen.
            $Self->Is(
                $Selenium->execute_script("return \$('.Header h2').text().trim()"),
                'System Settings (3/4)',
                'Loaded 3/4 screen - System Settings'
            );

            # Go to next step of installation (Mail Configuration).
            $Selenium->WaitFor(
                JavaScript => 'return typeof($) === "function" && $("#CheckMXRecord").length === 1;'
            );

            # The fieldset has no jQuery event handlers, so just wait for the form to be complete.
            $Selenium->WaitFor(
                JavaScript =>
                    'return typeof($) === "function" && $("div.SaveButtons button[type=submit]").length === 1;'
            );

            $Selenium->find_element("//button[\@type='submit']")->VerifiedClick();
            $Selenium->WaitFor(
                Time       => 300,
                JavaScript =>
                    'return typeof($) === "function" && $(".Header h2").text().trim() === "Mail Configuration (3/4)";'
            );

            # Verify we are on the the third screen.
            $Self->Is(
                $Selenium->execute_script("return \$('.Header h2').text().trim()"),
                'Mail Configuration (3/4)',
                'Loaded 3/4 screen - Mail Configuration'
            );

            $Selenium->WaitForjQueryEventBound(
                CSSSelector => '#ButtonSkipMail',
            );

            # Go to last step of installation.
            $Selenium->find_element( '#ButtonSkipMail', 'css' )->click();
            $Selenium->WaitFor(
                Time       => 300,
                JavaScript =>
                    'return typeof($) === "function" && $(".Header h2").text().trim() === "Finished (4/4)";'
            );

            # Verify we are on the last screen.
            $Self->Is(
                $Selenium->execute_script("return \$('.Header h2').text().trim()"),
                'Finished (4/4)',
                'Loaded 4/4 screen'
            );

            my @DatabaseXMLFiles = (
                "$Home/scripts/database/schema.xml",
                "$Home/scripts/database/initial_insert.xml",
            );

            # Connect to the new database explicitly, the system database is not the test database.
            $DBObject = $Kernel::OM->Create(
                'Kernel::System::DB',
                ObjectParams => {
                    DatabaseDSN  => $TestDatabase->{DatabaseDSN},
                    DatabaseUser => $TestDatabase->{DatabaseUser},
                    DatabasePw   => $TestDatabase->{DatabasePw},
                },
            );
            $Self->True(
                $DBObject,
                'Connected to the database created by the installer'
            ) || die;

            my @Tables = $DBObject->ListTables();

            # Count number of table elements in OTRS schema for comparison.
            my $XMLString = $MainObject->FileRead(
                Location => $DatabaseXMLFiles[0],
            );
            my $TableCount = () = ( ${$XMLString} =~ /<Table/g );
            $Self->Is(
                scalar @Tables,
                $TableCount,
                'OTRS tables are found'
            );

            # Try to login in new installed system.
            my $Password = $Selenium->execute_script("return \$('span.Emphasis').text().trim();");
            $Selenium->Login(
                Type     => 'Agent',
                User     => 'root@localhost',
                Password => $Password,
            );

            my $Product = $ConfigObject->Get('Product');
            my $Version = $ConfigObject->Get('Version');

            # Check for version tag in the footer.
            $Self->True(
                index( $Selenium->get_page_source(), "$Product $Version" ) > -1,
                "Version information present ($Product $Version)",
            );

            # Turn on secure mode.
            $HelperObject->ConfigSettingChange(
                Key   => 'SecureMode',
                Value => 1,
            );

            # Check that secure mode is honored.
            $Selenium->VerifiedGet("${ScriptAlias}installer.pl");

            # The error page only shows a generic error screen (without the message) and is rendered in the default
            #   language of the system, so check for the error screen and the absence of the installer form instead.
            my $PageSource        = $Selenium->get_page_source();
            my $SecureModeMessage = $Kernel::OM->Create('Kernel::Language')->Translate('SecureMode active!');
            my $ErrorScreenShown  = $Selenium->execute_script(
                'return $(".ErrorScreen").length === 1 && $("input[name=Action][value=Installer]").length === 0 ? 1 : 0;'
            );
            $Self->True(
                $ErrorScreenShown
                    || index( $PageSource, 'SecureMode active!' ) > -1
                    || index( $PageSource, $SecureModeMessage ) > -1,
                'Secure mode is active'
            );
        };

        # Catch any exceptions raised during the test.
        if ($@) {
            $Selenium->HandleError($@);
            $Self->Is(
                $@,
                undef,
                'Errors encountered during install process'
            );
        }
        else {
            $Self->False(
                $@,
                'No trappable errors encountered'
            );
        }

        # Restore original configuration.
        system("cp $ConfigPmFileBackup $ConfigPmFile") if -e $ConfigPmFileBackup;
        system("rm $ConfigPmFileBackup")               if -e $ConfigPmFileBackup;

        if ( -e $ZZZAAutoFileBackup ) {
            system("cp -p $ZZZAAutoFileBackup $ZZZAAutoFile");
            system("rm $ZZZAAutoFileBackup");
        }

        # Disconnect from the test database and remove it together with the database user the installer has created.
        undef $DBObject;
        if ($CreateDatabase) {
            $Self->True(
                $TestDatabaseRemove->(),
                "Removed test database '$DBName' and user '$NewDBUser'"
            );
        }
    }
);

# Discard the Selenium object before unit test helper object goes out of scope. This will demolish the object before
#   restoring database configuration, and prevents issues with Selenium cleanup because of empty database.
$Kernel::OM->ObjectsDiscard( Objects => ['Kernel::System::UnitTest::Selenium'] );

1;
