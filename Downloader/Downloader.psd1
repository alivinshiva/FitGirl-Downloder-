@{
    RootModule        = 'Downloader.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = '49acc9cc-06f1-4dfa-9303-11441326ad1b'
    Author            = 'downloader contributors'
    CompanyName       = 'Community'
    Copyright         = '(c) 2026 downloader contributors. MIT License.'
    Description       = 'Resumable, parallel bulk file downloader for PowerShell 7+ (curl-powered) with live progress, Markdown status file, retries and logs.'
    PowerShellVersion = '7.0'
    FunctionsToExport = @('Start-BulkDownload')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('downloader', 'download', 'curl', 'bulk', 'parallel', 'resume', 'powershell')
            ProjectUri = ''
            LicenseUri = ''
            ReleaseNotes = 'Initial release.'
        }
    }
}
