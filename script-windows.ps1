#Requires -Version 5.1
#Requires -RunAsAdministrator

<#
.SYNOPSIS
    eMarketingEye Development Environment Setup Script for Windows
    
.DESCRIPTION
    This script automates the setup of local development environments for eMarketingEye projects on Windows systems.
    It handles repository cloning, WordPress integration, SSL certificate generation, and Docker container management.
    
.PARAMETER Project
    The domain name for the project (e.g., local.emarketingeye.com)
    
.PARAMETER CloneUrl
    The GitLab repository URL (SSH format)
    
.PARAMETER Operation
    The operation to perform: add, remove, or restart
    
.PARAMETER Branch
    The Git branch to use (default: develop)
    
.EXAMPLE
    .\script-windows-improved.ps1
    
.NOTES
    This script must be run as Administrator due to hosts file and certificate store modifications.
    Requires Docker Desktop, Git, AWS CLI, and OpenSSL to be installed and configured.
#>

param(
    [Parameter(Mandatory = $false)]
    [string]$Project,
    
    [Parameter(Mandatory = $false)]
    [string]$CloneUrl,
    
    [Parameter(Mandatory = $false)]
    [ValidateSet("add", "remove", "restart")]
    [string]$Operation,
    
    [Parameter(Mandatory = $false)]
    [string]$Branch = "develop"
)

# Script Configuration
$data_dir = "projects"
$wp_dir = "wordpress-versions"
$hostsfile = "C:\Windows\System32\drivers\etc\hosts"
$backupFile = "C:\Windows\System32\drivers\etc\hosts.backup.$(Get-Date -Format 'yyyyMMdd_HHmmss')"

# Color definitions for output
$Colors = @{
    Info    = "Cyan"
    Success = "Green"
    Warning = "Yellow"
    Error   = "Red"
}

# Function to write colored output
function Write-Status {
    param(
        [string]$Message,
        [string]$Type = "Info"
    )
    
    $color = $Colors[$Type]
    Write-Host "[$Type] $Message" -ForegroundColor $color
}

# Function to check if running as administrator
function Test-Administrator {
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentUser)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Function to check required tools
function Test-RequiredTools {
    Write-Status "Checking required tools..." "Info"
    
    $missingTools = @()
    $requiredTools = @("docker", "git", "aws")
    
    foreach ($tool in $requiredTools) {
        try {
            $null = Get-Command $tool -ErrorAction Stop
        }
        catch {
            $missingTools += $tool
        }
    }
    
    if ($missingTools.Count -gt 0) {
        Write-Status "Missing required tools: $($missingTools -join ', ')" "Error"
        Write-Status "Please install the missing tools and try again" "Error"
        exit 1
    }
    
    # Check if Docker Desktop is running
    try {
        $null = docker info 2>$null
    }
    catch {
        Write-Status "Docker Desktop is not running. Please start Docker Desktop and try again" "Error"
        exit 1
    }
    
    Write-Status "All required tools are available" "Success"
}

# Function to backup hosts file
function Backup-HostsFile {
    Write-Status "Backing up hosts file..." "Info"
    try {
        Copy-Item -Path $hostsfile -Destination $backupFile -Force
        Write-Status "Hosts file backed up to $backupFile" "Success"
    }
    catch {
        Write-Status "Failed to backup hosts file: $($_.Exception.Message)" "Error"
        exit 1
    }
}

# Function to validate input parameters
function Test-InputParameters {
    if (-not $Project) {
        $script:Project = Read-Host 'Enter The Domain Name of the site to Add/Remove (ex:- local.emarketingeye.com)'
    }
    
    if (-not $CloneUrl) {
        $script:CloneUrl = Read-Host 'Enter Git Clone URL(SSH)'
    }
    
    if (-not $Operation) {
        $script:Operation = Read-Host 'Do you want to "add" a website or to "remove" a website from your local environment or "restart" a running app? (add/remove/restart)'
    }
    
    # Validate domain format
    if ($Project -notmatch '^local\..+\.com$') {
        Write-Status "Invalid domain format. Expected format: local.example.com" "Error"
        exit 1
    }
    
    # Validate Git URL format
    if ($CloneUrl -notmatch '^git@.+\.git$') {
        Write-Status "Invalid Git URL format. Expected SSH format: git@gitlab.com:user/repo.git" "Error"
        exit 1
    }
}

# Function to extract project information
function Get-ProjectInfo {
    # Extract project folder name from clone URL
    $script:projectfolder = $CloneUrl.Split('/')[-1] -replace '\.git$', ''
    Write-Status "Project Folder: $projectfolder" "Info"
    
    # Replace dots with hyphens for app name
    $script:appname = $projectfolder -replace '\.', '-'
    
    # Check if the app is running
    $script:dockerapp = docker ps 2>$null | Select-String "$appname" | Select-Object -First 1
    $script:dockerappfiltered = docker ps -f name="$appname" --format '{{.Names}}' 2>$null
    Write-Status "Docker App: $dockerappfiltered" "Info"
}

# Function to create directories
function New-ProjectDirectories {
    Write-Status "Creating project directories..." "Info"
    
    $directories = @(
        "..\$data_dir",
        "..\$wp_dir"
    )
    
    foreach ($dir in $directories) {
        try {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        catch {
            Write-Status "Failed to create directory $dir : $($_.Exception.Message)" "Error"
        }
    }
}

# Function to download WordPress
function Download-WordPress {
    param(
        [string]$WordPressVersion,
        [string]$WordPressFile
    )
    
    Write-Status "Setting up WordPress files..." "Info"
    
    try {
        # Create WordPress version directory
        New-Item -ItemType Directory -Force -Path "..\$wp_dir\$WordPressVersion" | Out-Null
        
        # Download WordPress if not exists
        if (-not (Test-Path -Path "..\$wp_dir\$WordPressFile" -PathType Leaf)) {
            Write-Status "Downloading $WordPressFile..." "Info"
            Invoke-WebRequest -Uri "https://wordpress.org/$WordPressFile" -OutFile "..\$wp_dir\$WordPressFile" -UseBasicParsing
        }
        else {
            Write-Status "$WordPressFile exists" "Info"
        }
        
        # Extract WordPress
        tar -xzf "..\$wp_dir\$WordPressFile" --strip-components=1 --directory "..\$wp_dir\$WordPressVersion"
        
        # Remove default themes and copy WordPress content
        Remove-Item "..\$data_dir\$projectfolder\src\wp-content\themes\twenty*" -Recurse -ErrorAction SilentlyContinue
        Copy-Item -Path "..\$wp_dir\$WordPressVersion\wp-content\*" -Destination "..\$data_dir\$projectfolder\src\wp-content\" -Recurse -Force
        
        Write-Status "WordPress files prepared" "Success"
    }
    catch {
        Write-Status "Failed to setup WordPress: $($_.Exception.Message)" "Error"
        throw
    }
}

# Function to enable SSL
function Enable-SSL {
    Write-Status "Setting up SSL certificate for $Project..." "Info"
    
    try {
        # Create certificate directory
        New-Item -ItemType Directory -Force -Path ".\certificates\$Project" | Out-Null
        
        # Update openssl.cnf file
        Write-Status "Updating openssl.cnf file..." "Info"
        docker run --rm -v "${PWD}/certificates:/work" -it nginx /bin/bash -c "sed -i 's/DNS.1.*/DNS.1 = $Project/g' /work/openssl.cnf && sed -i 's/DNS.2.*/DNS.2 = *.$Project/g' /work/openssl.cnf"
        
        # Generate SSL certificate
        Write-Status "Creating SSL certificate..." "Info"
        docker run --rm -v "${PWD}/certificates:/work" -it nginx /bin/bash -c "openssl genrsa -out /work/$Project/$Project.key 4096 && openssl req -subj '/CN=$Project' -new -sha256 -key /work/$Project/$Project.key -out /work/$Project/$Project.csr -config /work/openssl.cnf && openssl x509 -req -days 3650 -in /work/$Project/$Project.csr -signkey /work/$Project/$Project.key -out /work/$Project/$Project.crt -extensions v3_req -extfile /work/openssl.cnf"
        
        Write-Status "SSL certificate generated!" "Success"
        
        # Import certificate to Windows Certificate Store
        Write-Status "Importing certificate to Windows Certificate Store..." "Info"
        Import-Certificate -FilePath ".\certificates\$Project\$Project.crt" -CertStoreLocation Cert:\LocalMachine\Root
        
        # Create Nginx configuration
        Write-Status "Creating Nginx configuration..." "Info"
        $nginxConfig = @"
server {
    listen 80;
    server_name $Project;
    location / {
        return 301 https://`$host`$request_uri;
    }
}

server {
    listen 443 ssl;
    server_name $Project;
    ssl_certificate /etc/nginx/certificates/$Project/$Project.crt;
    ssl_certificate_key /etc/nginx/certificates/$Project/$Project.key;
    client_max_body_size 100M;

    # Set proxy headers for the passthrough
    proxy_set_header Host `$host;
    proxy_set_header X-Real-IP `$remote_addr;
    proxy_set_header X-Forwarded-For `$proxy_add_x_forwarded_for;

    location / {
        resolver 127.0.0.11;
        set `$target $appname;
        proxy_pass http://`$target;
        proxy_cache off;
        proxy_buffer_size 128k;
        proxy_buffers 4 256k;
        proxy_busy_buffers_size 256k;
    }
}
"@
        
        Set-Content -Path ".\conf\$Project.conf" -Value $nginxConfig -Force
        
        # Add hosts file entry
        Write-Status "Adding entry to hosts file..." "Info"
        "127.0.0.1 $Project" | Add-Content -PassThru $hostsfile
        Write-Status "Successfully added entry to hosts file" "Success"
        
        # Restart proxy server
        Write-Status "Restarting proxy server..." "Info"
        docker-compose down
        docker-compose up -d --remove-orphans
        
        Write-Status "SSL setup complete! Please browse https://$Project in your browser" "Success"
    }
    catch {
        Write-Status "Failed to setup SSL: $($_.Exception.Message)" "Error"
        throw
    }
}

# Function to run project
function Start-Project {
    Write-Status "Starting project..." "Info"
    
    try {
        $projectPath = Join-Path (Get-Location) "..\$data_dir\$projectfolder"
        Push-Location $projectPath
        
        # Set the wp_domain environment variable for the container
        Write-Status "Setting wp_domain environment variable to: $Project" "Info"
        
        # Update docker-compose.yml with wp_domain environment variable
        $updateResult = Update-DockerComposeWithDomain -ProjectPath (Get-Location) -Domain $Project
        
        if (-not $updateResult) {
            Write-Status "Warning: Could not update docker-compose.yml with wp_domain" "Warning"
        }
        
        docker-compose build
        docker-compose up -d --remove-orphans
        git config core.filemode false
        # Note: chmod is not available in Windows PowerShell, permissions are handled differently
        Pop-Location
    }
    catch {
        Write-Status "Failed to start project: $($_.Exception.Message)" "Error"
        Pop-Location
        throw
    }
}

# Function to stop project
function Stop-Project {
    Write-Status "Stopping project..." "Info"
    
    try {
        $projectPath = Join-Path (Get-Location) "..\$data_dir\$projectfolder"
        Push-Location $projectPath
        docker-compose down --remove-orphans
        Pop-Location
    }
    catch {
        Write-Status "Failed to stop project: $($_.Exception.Message)" "Error"
        Pop-Location
        throw
    }
}

# Function to pull latest changes
function Update-GitRepository {
    Write-Status "Pulling latest changes..." "Info"
    
    try {
        $projectPath = Join-Path (Get-Location) "..\$data_dir\$projectfolder"
        Push-Location $projectPath
        git pull
        Pop-Location
    }
    catch {
        Write-Status "Failed to pull changes: $($_.Exception.Message)" "Error"
        Pop-Location
        throw
    }
}

# Function to remove hosts entry
function Remove-HostsEntry {
    param([string]$HostName)
    
    Write-Status "Removing entry from hosts file..." "Info"
    
    $content = Get-Content $hostsfile
    $newContent = $content | Where-Object { $_ -notmatch $HostName }
    
    if ($newContent.Count -ne $content.Count) {
        Set-Content -Path $hostsfile -Value $newContent -Force
        Write-Status "Removed entry for $HostName from hosts file" "Success"
    }
    else {
        Write-Status "No entry found for $HostName in hosts file" "Warning"
    }
}

# Function to get WordPress version from .env file
function Get-WordPressVersion {
    param([string]$ProjectPath)
    
    try {
        $envContent = Get-Content "$ProjectPath\.env"
        $wpVersionLine = $envContent | Select-String "WP_VERSION" -CaseSensitive
        $wpVersion = $wpVersionLine -replace '.*=', ''
        return $wpVersion.Trim()
    }
    catch {
        Write-Status "Failed to read WordPress version from .env file" "Error"
        throw
    }
}

# Function to update docker-compose.yml with wp_domain environment variable
function Update-DockerComposeWithDomain {
    param([string]$ProjectPath, [string]$Domain)
    
    try {
        $dockerComposeFile = Join-Path $ProjectPath "docker-compose.yml"
        
        if (-not (Test-Path $dockerComposeFile)) {
            Write-Status "docker-compose.yml not found at $dockerComposeFile" "Warning"
            return $false
        }
        
        # Backup original file
        $backupFile = "$dockerComposeFile.backup"
        if (-not (Test-Path $backupFile)) {
            Copy-Item $dockerComposeFile $backupFile
            Write-Status "Created backup of docker-compose.yml" "Info"
        }
        
        # Read the content
        $content = Get-Content $dockerComposeFile -Raw
        
        # Check if wp_domain is already set
        if ($content -match "wp_domain=$Domain") {
            Write-Status "wp_domain already set to $Domain in docker-compose.yml" "Info"
            return $true
        }
        
        # Remove any existing wp_domain entries
        $content = $content -replace "\s+-\s+wp_domain=.*\n?", ""
        
        # Find the main service (usually the first service without 'nginx' or 'proxy' in the name)
        $lines = $content -split "`n"
        $modifiedLines = @()
        $inMainService = $false
        $environmentAdded = $false
        
        foreach ($line in $lines) {
            $modifiedLines += $line
            
            # Check if we're in a service definition (not nginx or proxy)
            if ($line -match "^\s+\w+:" -and $line -notmatch "nginx|proxy|redis|mysql|mariadb") {
                $inMainService = $true
                continue
            }
            
            # If we're in the main service and haven't added environment yet
            if ($inMainService -and -not $environmentAdded) {
                # Look for image: or build: to add environment before it
                if ($line -match "^\s+(image|build):") {
                    # Insert environment section before this line
                    $indent = $line -replace "^(\s+).*", '$1'
                    $modifiedLines[-1] = "$indent`environment:"
                    $modifiedLines += "$indent  - wp_domain=$Domain"
                    $modifiedLines += $line
                    $environmentAdded = $true
                    continue
                }
                # If we find an existing environment section
                elseif ($line -match "^\s+environment:") {
                    $modifiedLines[-1] = $line
                    $modifiedLines += "$($line -replace '^(\s+)environment:', '$1  - wp_domain=$Domain')"
                    $environmentAdded = $true
                    continue
                }
            }
            
            # Reset service flag when we hit another top-level key
            if ($line -match "^\w+:" -and $line -notmatch "^\s+") {
                $inMainService = $false
            }
        }
        
        # Write the modified content
        $modifiedContent = $modifiedLines -join "`n"
        Set-Content $dockerComposeFile $modifiedContent -Force
        
        Write-Status "Updated docker-compose.yml with wp_domain=$Domain" "Success"
        return $true
    }
    catch {
        Write-Status "Failed to update docker-compose.yml: $($_.Exception.Message)" "Error"
        return $false
    }
}

# Main script execution
try {
    Write-Status "Starting Windows Development Environment Setup" "Info"
    Write-Status "===============================================" "Info"
    
    # Check administrator privileges
    if (-not (Test-Administrator)) {
        Write-Status "This script must be run as Administrator" "Error"
        Write-Status "Please run PowerShell as Administrator and try again" "Error"
        exit 1
    }
    
    # Check requirements
    Test-RequiredTools
    
    # Backup hosts file
    Backup-HostsFile
    
    # Validate and get input parameters
    Test-InputParameters
    
    # Get project information
    Get-ProjectInfo
    
    # Create directories
    New-ProjectDirectories
    
    # AWS ECR Login
    Write-Status "Logging into eMarketingEye docker image repository..." "Info"
    aws ecr get-login-password --region ap-southeast-1 | docker login --username AWS --password-stdin 085813410481.dkr.ecr.ap-southeast-1.amazonaws.com
    
    # Main logic based on operation
    switch ($Operation.ToLower()) {
        { $_ -in @("add", "restart") -and $dockerapp } {
            Write-Status "Adding/restarting existing project..." "Info"
            
            $currentPath = Get-Location
            Stop-Project
            
            # Get WordPress version and file
            $wpVersion = Get-WordPressVersion "..\$data_dir\$projectfolder"
            $wpFile = "wordpress-$wpVersion.tar.gz"
            
            Update-GitRepository
            Download-WordPress -WordPressVersion $wpVersion -WordPressFile $wpFile
            
            # Temporary copy WordPress to build directory
            Copy-Item -Path "..\$wp_dir\$wpVersion" -Destination "..\$data_dir\$projectfolder\build\$wpVersion" -Recurse -Force
            Start-Project
            Remove-Item "..\$data_dir\$projectfolder\build\$wpVersion" -Recurse -Force
            
            # Check if project started successfully
            $dockerapp = docker ps 2>$null | Select-String "$appname" | Select-Object -First 1
            if (-not $dockerapp) {
                Write-Status "Starting the project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project" "Error"
            }
            else {
                Write-Status "Enabling SSL for the project..." "Info"
                Enable-SSL
            }
        }
        
        { $_ -eq "add" -and -not $dockerapp } {
            Write-Status "Adding new project..." "Info"
            
            Write-Status "$appname app is not running. Starting the app..." "Warning"
            
            # Start proxy first
            Write-Status "Starting proxy server..." "Info"
            docker-compose up -d
            
            # Clone repository
            Write-Status "Cloning repository..." "Info"
            git clone $CloneUrl -b $Branch "..\$data_dir\$projectfolder"
            
            # Get WordPress version and file
            $wpVersion = Get-WordPressVersion "..\$data_dir\$projectfolder"
            $wpFile = "wordpress-$wpVersion.tar.gz"
            
            Update-GitRepository
            Download-WordPress -WordPressVersion $wpVersion -WordPressFile $wpFile
            
            # Temporary copy WordPress to build directory
            Copy-Item -Path "..\$wp_dir\$wpVersion" -Destination "..\$data_dir\$projectfolder\build\$wpVersion" -Recurse -Force
            Start-Project
            Remove-Item "..\$data_dir\$projectfolder\build\$wpVersion" -Recurse -Force
            
            # Check if project started successfully
            $dockerapp = docker ps 2>$null | Select-String "$appname" | Select-Object -First 1
            if (-not $dockerapp) {
                Write-Status "Starting the project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project" "Error"
            }
            else {
                Write-Status "Enabling SSL for the project..." "Info"
                Enable-SSL
            }
        }
        
        "remove" {
            Write-Status "Removing project..." "Info"
            
            # Restore original docker-compose.yml if backup exists
            try {
                $projectPath = Join-Path (Get-Location) "..\$data_dir\$projectfolder"
                Push-Location $projectPath
                if (Test-Path "docker-compose.yml.backup") {
                    Write-Status "Restoring original docker-compose.yml..." "Info"
                    Copy-Item "docker-compose.yml.backup" "docker-compose.yml" -Force
                    Remove-Item "docker-compose.yml.backup" -Force
                    Write-Status "Restored original docker-compose.yml" "Success"
                }
                Pop-Location
            }
            catch {
                Write-Status "Failed to restore docker-compose.yml: $($_.Exception.Message)" "Warning"
                Pop-Location
            }
            
            # Remove configuration and certificates
            Write-Status "Removing configuration and certificates..." "Info"
            Remove-Item ".\certificates\$Project" -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item ".\conf\$Project.conf" -Force -ErrorAction SilentlyContinue
            
            # Remove certificate from Certificate Store
            Write-Status "Removing certificate from Certificate Store..." "Info"
            Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Subject -match $Project } | Remove-Item -Force
            
            # Remove hosts entry
            Remove-HostsEntry -HostName $Project
            
            # Stop project
            $currentPath = Get-Location
            Stop-Project
            
            # Restart proxy server
            Write-Status "Restarting proxy server..." "Info"
            docker-compose down
            docker-compose up -d --remove-orphans
            
            Write-Status "Successfully removed $Project from your local environment" "Success"
        }
        
        default {
            Write-Status "Invalid operation. Answer should be either 'add', 'remove', or 'restart'" "Error"
            exit 1
        }
    }
    
    Write-Status "Script execution completed successfully!" "Success"
}
catch {
    Write-Status "Script execution failed: $($_.Exception.Message)" "Error"
    Write-Status "Check the error details above and try again" "Error"
    exit 1
}
finally {
    # Cleanup any temporary variables or resources
    if (Test-Path variable:currentPath) {
        Set-Location $currentPath
    }
} 