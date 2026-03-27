$data_dir = "projects"
$wp_dir = "wordpress-versions"
$hostsfile = "C:\Windows\System32\drivers\etc\hosts"
$backupFile = "C:\Windows\System32\drivers\etc\hosts.bak"
Copy-Item -Path $hostsFile -Destination $backupFile -Force

#Do not edit beyond ths line
####################################################################################
####################################################################################

Write-Output "Login to eMarketingEye docker image repository"
aws ecr get-login-password --region ap-southeast-1 | docker login --username AWS --password-stdin 085813410481.dkr.ecr.ap-southeast-1.amazonaws.com

# Reading project name and the app name
$project= Read-Host 'Enter The Domain Name of the site to Add/Remove (ex:- local.emarketingeye.com)'
$cloneurl = Read-Host 'Enter Git Clone URL(SSH)'

#Remove everything before '/' in the clone url and remove '.git' part from the URL to get the project folder name
$projectfolder = $cloneurl
$projectfolder = $projectfolder.Substring($projectfolder.lastIndexOf('/')+1)
$projectfolder = $projectfolder.Substring(0, $projectfolder.lastIndexOf('.'))
$projectfolder = "$projectfolder"
Write-Output "Project folder: $projectfolder"

#Replace every occurance of '.' from '-' from the project folder to determine appname
$appname = $projectfolder
$appname = $appname.replace(".","-")

# Check if the app is running
$dockerapp = docker ps | Select-String "$appname"
$dockerappfiltered = docker ps -f name=$appname --format '{{.Names}}'
Write-Output "Docker App: $dockerappfiltered"

New-item -ItemType Directory -Force -Path ..\$data_dir

$answer= Read-Host 'Do you want to "add" a website or to "remove" a website from your local environment or "restart" a running app?  (add/remove/restart)'

function download-wordpress {
    # Download wordpress file if not exists
    New-item -ItemType Directory -Force -Path ..\$wp_dir
    New-item -ItemType Directory -Force -Path ..\$wp_dir\$wp_ver

    if (-not(Test-Path -Path ..\$wp_dir\$wp_file -PathType Leaf)) {
        Write-Output "Downloading $wp_file"

        Invoke-WebRequest -Uri https://wordpress.org/$wp_file -OutFile ..\$wp_dir\$wp_file
    }
    else {
        Write-Output "$wp_file exists"
    }
    tar -xzf ..\$wp_dir\$wp_file --strip-components=1 --directory ..\$wp_dir\$wp_ver

    Remove-Item "..\$data_dir\$projectfolder\src\wp-content\themes\twenty*" -Recurse
    Copy-Item -Path "..\$wp_dir\$wp_ver\wp-content\*"  -Destination "..\$data_dir\$projectfolder\src\wp-content\" -Recurse -ErrorVariable capturedErrors -ErrorAction SilentlyContinue
    #Suppress already exists warnings
    $capturedErrors | foreach-object { if ($_ -notmatch "already exists") { write-error $_ } }
    ###############################################
}

function enable-ssl {
# Create SSL Certificate
Write-Output 'Updating openssl.cnf file'
mkdir .\certificates\$project -ErrorVariable capturedErrors -ErrorAction SilentlyContinue
$capturedErrors | foreach-object { if ($_ -notmatch "already exists") { write-error $_ } }
docker run --rm -v ${PWD}/certificates:/work -it nginx /bin/bash -c "sed -i 's/DNS.1.*/DNS.1 = $project/g' /work/openssl.cnf && sed -i 's/DNS.2.*/DNS.2 = *.$project/g' /work/openssl.cnf"

Write-output 'Creating the Certificate.....'
docker run --rm -v ${PWD}/certificates:/work -it nginx /bin/bash -c "openssl genrsa -out /work/$project/$project.key 4096 && openssl req -subj '/CN=$project' -new -sha256 -key /work/$project/$project.key -out /work/$project/$project.csr -config /work/openssl.cnf && openssl x509 -req -days 3650 -in /work/$project/$project.csr -signkey /work/$project/$project.key -out /work/$project/$project.crt -extensions v3_req -extfile /work/openssl.cnf"
Write-output 'SSL Keays Genarated!'

#Import previously created certificate to the trusted root certificate store
Import-Certificate -FilePath .\certificates\$project\$project.crt -CertStoreLocation Cert:\LocalMachine\Root

# Create Nginx conf file restart the proxy
Write-output 'Creating Nginx conf'
New-Item .\conf\$project.conf -ErrorVariable capturedErrors -ErrorAction SilentlyContinue
#Suppress already exists warnings
$capturedErrors | foreach-object { if ($_ -notmatch "already exists") { write-error $_ } }
Set-Content .\conf\$project.conf 'server {
    listen 80;
    server_name local.example.com;
    location / {
    return 301 https://$host$request_uri;
    }
}

server{
    listen 443 ssl;
    server_name local.example.com;
    ssl_certificate /etc/nginx/certificates/local.example.com/local.example.com.crt;
    ssl_certificate_key /etc/nginx/certificates/local.example.com/local.example.com.key;
    client_max_body_size 100M;

    # Set proxy headers for the passthrough
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;

    location / {
        resolver 127.0.0.11;
        set $target example;
        proxy_pass http://$target;
        proxy_cache off;
        proxy_buffer_size 128k;
        proxy_buffers 4 256k;
        proxy_busy_buffers_size 256k;
    }
}'

# Replace local.example.com from the project name
(Get-Content .\conf\$project.conf) | ForEach-Object {$_.replace("server_name local.example.com", "server_name $project").replace("/etc/nginx/certificates/local.example.com/local.example.com.crt", "/etc/nginx/certificates/$project/$project.crt").replace("/etc/nginx/certificates/local.example.com/local.example.com.key", "/etc/nginx/certificates/$project/$project.key").replace("example", "$appname")} | Set-Content .\conf\$project.conf -Force

# Add hosts file entry
"127.0.0.1 $project" | Add-Content -PassThru $hostsfile

Write-Output 'Restarting the proxy server'
docker-compose down
docker-compose up -d --remove-orphans
Write-Output "Success! Please browse https://$project on browser"
}

function run-project {
   Set-Location ..\$data_dir\$projectfolder
   docker-compose build
   docker-compose up -d --remove-orphans
   Set-Location $path
}

function stop-project {
   Set-Location ..\$data_dir\$projectfolder
   docker-compose down --remove-orphans
   Set-Location $path
}
function git-pull {
    Set-Location ..\$data_dir\$projectfolder
    git pull
    Set-Location $path
 }

function Remove-HostsEntry {
    param(
        [string]$HostName
    )

    $hostsFile = "C:\Windows\System32\drivers\etc\hosts"
    $content = Get-Content $hostsFile
    $newContent = $content | Where-Object { $_ -notmatch $HostName }

    if ($newContent.Count -ne $content.Count) {
        Set-Content -Path $hostsFile -Value $newContent -Force
        Write-Output "Removed entry for $HostName from hosts file."
    } else {
        Write-Output "No entry found for $HostName in hosts file."
    }
}

# If the answer is add and the app also running
if($answer -eq 'add' -or $answer -eq 'restart' -and $null -ne $dockerapp){
    $path = ${PWD}
    stop-project

    #Retrieve Wordpress Version from the .env file
    $wp_ver = Get-Content ..\$data_dir\$projectfolder\.env | Select-String "WP_VERSION" -CaseSensitive
    $wp_ver = "$wp_ver"
    $wp_ver = $wp_ver.Substring($wp_ver.lastIndexOf('=')+1)
    $wp_file = "wordpress-$wp_ver.tar.gz"

    $path = ${PWD}
    git-pull
    download-wordpress
    Copy-Item -Path "..\$wp_dir\$wp_ver"  -Destination "..\$data_dir\$projectfolder\build\$wp_ver" -Recurse -ErrorVariable capturedErrors -ErrorAction SilentlyContinue
    #Suppress already exists warnings
    $capturedErrors | foreach-object { if ($_ -notmatch "already exists") { write-error $_ } }
    run-project
    Remove-Item "..\$data_dir\$projectfolder\build\$wp_ver" -Recurse

    $dockerapp = docker ps | Select-String "$appname"
    if($null -eq $dockerapp){
        Write-Output "Starting the Project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project"
    } else {
        Write-Output "Enabling SSL for the project..."
        enable-ssl
    }
}

# If the answer is add and the app is not running
elseif($answer -eq 'add' -and $null -eq $dockerapp){
    Write-Output "Error! $appname app is not running. Trying to start the app. If fails, Please go to the $projectfolder folder and run 'docker compose up  -d' and re-run this script"
    Write-Output "Starting the Project...."
    docker-compose up -d
    $branch = Read-Host 'Enter branch name (develop/preview/main)'
    git clone $cloneurl -b $branch ..\$data_dir\$projectfolder

    #Retrieve Wordpress Version from the .env file
    $wp_ver = Get-Content ..\$data_dir\$projectfolder\.env | Select-String "WP_VERSION" -CaseSensitive
    $wp_ver = "$wp_ver"
    $wp_ver = $wp_ver.Substring($wp_ver.lastIndexOf('=')+1)
    $wp_file = "wordpress-$wp_ver.tar.gz"

    $path = ${PWD}
    git-pull
    download-wordpress

    #Temporary copy downloaded wordpress directory to the build directory of the project and then delete
    Copy-Item -Path "..\$wp_dir\$wp_ver"  -Destination "..\$data_dir\$projectfolder\build\$wp_ver" -Recurse -ErrorVariable capturedErrors -ErrorAction SilentlyContinue
    #Suppress already exists warnings
    $capturedErrors | foreach-object { if ($_ -notmatch "already exists") { write-error $_ } }
    run-project
    Remove-Item "..\$data_dir\$projectfolder\build\$wp_ver" -Recurse

    $dockerapp = docker ps | Select-String "$appname"
    if($null -eq $dockerapp){
        Write-Output "Starting the Project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project"
    } else {
        Write-Output "Enabling SSL for the project..."
        enable-ssl
    }
}

# If the answer is remove
elseif($answer -eq 'remove'){
    # Removing the conf and certificates
    Write-Output 'Removing the conf and certificates'
    Remove-Item .\certificates\$project -Force
    Remove-Item .\conf\$project.conf -ErrorAction SilentlyContinue
    Get-ChildItem Cert:\LocalMachine\Root | Where-Object { $_.Subject -match "$project" } | Remove-Item

    # # Remove hosts file entry
    # #Set-Content -Path $hostsfile -Value (get-content -Path $hostsfile | Select-String -Pattern "$project" -NotMatch)
    # # Read the entire file content as a single string
    # $content = Get-Content -Path $hostsfile -Raw

    # # Filter the lines that do not match the pattern
    # $filteredContent = $content | Select-String -Pattern $project -NotMatch | ForEach-Object { $_.Line }

    # # Write the filtered content back to the file
    # Set-Content -Path $hostsfile -Value $filteredContent -Force

    Remove-HostsEntry -HostName $project

    $path = ${PWD}
    stop-project

    Write-Output 'Restarting the proxy server'
    docker-compose down
    docker-compose up -d --remove-orphans

    Write-Output "Successfully removed $project from your local environment"
}

else {
    write-host("No Proper input recieved. Answer should be either add or remove")
}
