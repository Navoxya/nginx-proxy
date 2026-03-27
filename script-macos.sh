#!/bin/bash

# macOS Development Environment Setup Script
# Based on Ubuntu and Windows scripts for eMarketingEye projects

data_dir="projects"
wp_dir="wordpress-versions"
hostsfile="/etc/hosts"
backupFile="/etc/hosts.backup.$(date +%Y%m%d_%H%M%S)"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_status() {
    echo -e "${BLUE}[INFO]${NC} $1"git 
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Check if running as root (required for hosts file and certificate operations)
check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "This script must be run as root (use sudo)"
        print_error "Run: sudo $0"
        exit 1
    fi
}

# Check required tools
check_requirements() {
    print_status "Checking required tools..."
    
    local missing_tools=()
    
    # Check for required commands
    for cmd in docker git aws; do
        if ! command -v $cmd &> /dev/null; then
            missing_tools+=($cmd)
        fi
    done
    
    if [[ ${#missing_tools[@]} -gt 0 ]]; then
        print_error "Missing required tools: ${missing_tools[*]}"
        print_error "Please install the missing tools and try again"
        exit 1
    fi
    
    # Check if Docker Desktop is running
    if ! docker info &> /dev/null; then
        print_error "Docker Desktop is not running. Please start Docker Desktop and try again"
        exit 1
    fi
    
    print_success "All required tools are available"
}

# Backup hosts file
backup_hosts() {
    print_status "Backing up hosts file..."
    cp "$hostsfile" "$backupFile"
    print_success "Hosts file backed up to $backupFile"
}

# Main script starts here
print_status "Starting macOS Development Environment Setup"
print_status "=============================================="

# Check root privileges
check_root

# Check requirements
check_requirements

# Backup hosts file
backup_hosts

print_status "Login to the Image repository"
aws ecr get-login-password --region ap-southeast-1 | docker login --username AWS --password-stdin 085813410481.dkr.ecr.ap-southeast-1.amazonaws.com

# Reading project name and the app name
echo ""
read -p "Enter The Domain Name of the site to Add/Remove (ex:- local.emarketingeye.com): " project
read -p "Enter Git Clone URL(SSH): " cloneurl

# Get current user (not root user)
current_user=$(logname || echo $SUDO_USER || echo $USER)

# Ensure we have a valid user name
if [[ -z "$current_user" ]]; then
    current_user="$(whoami)"
fi

# Create data directory
mkdir -p "../$data_dir"
chown -R "$current_user" "../$data_dir"

# Extract project folder name from clone URL
projectfolder=$(echo "$cloneurl" | sed 's/.*\///' | sed 's/\.git$//')
print_status "Project Folder: $projectfolder"

# Replace dots with hyphens for app name
appname=$(echo "$projectfolder" | sed 's/\./-/g')

# Check if the app is running
dockerapp=$(docker ps | grep "$appname" || true)
dockerappfiltered=$(docker ps -f name="$appname" --format '{{.Names}}' 2>/dev/null || echo "")
print_status "Docker App: $dockerappfiltered"

echo ""
read -p 'Do you want to "add" a website or to "remove" a website from your local environment or "restart" a running app? (add/remove/restart): ' answer

# Function to download WordPress
download_wordpress() {
    print_status "Setting up WordPress files..."
    
    # Create WordPress directory
    mkdir -p "../$wp_dir/$wp_ver"
    
    if [[ -f "../$wp_dir/$wp_file" ]]; then
        print_status "$wp_file exists."
    else
        print_status "Downloading $wp_file..."
        curl -L "https://wordpress.org/$wp_file" -o "../$wp_dir/$wp_file"
    fi
    
    # Extract WordPress
    tar -xzf "../$wp_dir/$wp_file" --strip-components=1 --directory "../$wp_dir/$wp_ver"
    chown -R "$current_user" "../$wp_dir"
    
    # Remove default themes and copy WordPress content
    rm -rf "../$data_dir/$projectfolder/src/wp-content/themes/twenty"*
    cp -rp "../$wp_dir/$wp_ver/wp-content/"* "../$data_dir/$projectfolder/src/wp-content/"
    
    print_success "WordPress files prepared"
}

# Function to enable SSL
enable_ssl() {
    print_status "Setting up SSL certificate for $project..."
    
    # Create certificate directory
    mkdir -p "./certificates/$project"
    
    # Update openssl.cnf file
    print_status "Updating openssl.cnf file..."
    docker run --rm -v "$(pwd)/certificates:/work" -it nginx /bin/bash -c "sed -i 's/DNS.1.*/DNS.1 = $project/g' /work/openssl.cnf && sed -i 's/DNS.2.*/DNS.2 = *.$project/g' /work/openssl.cnf"
    
    # Generate SSL certificate
    print_status "Creating SSL certificate..."
    docker run --rm -v "$(pwd)/certificates:/work" -it nginx /bin/bash -c "openssl genrsa -out /work/$project/$project.key 4096 && openssl req -subj '/CN=$project' -new -sha256 -key /work/$project/$project.key -out /work/$project/$project.csr -config /work/openssl.cnf && openssl x509 -req -days 3650 -in /work/$project/$project.csr -signkey /work/$project/$project.key -out /work/$project/$project.crt -extensions v3_req -extfile /work/openssl.cnf"
    
    print_success "SSL certificate generated!"
    
    # Set proper permissions
    chown -R "$current_user" "./certificates/$project"
    
    # Import certificate to macOS Keychain
    print_status "Importing certificate to macOS Keychain..."
    security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "./certificates/$project/$project.crt"
    
    # Create Nginx configuration
    print_status "Creating Nginx configuration..."
    cat > "./conf/$project.conf" << EOF
server {
    listen 80;
    server_name $project;
    location / {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl;
    server_name $project;
    ssl_certificate /etc/nginx/certificates/$project/$project.crt;
    ssl_certificate_key /etc/nginx/certificates/$project/$project.key;
    client_max_body_size 100M;

    # Set proxy headers for the passthrough
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;

    location / {
        resolver 127.0.0.11;
        set \$target $appname;
        proxy_pass http://\$target;
        proxy_cache off;
        proxy_buffer_size 128k;
        proxy_buffers 4 256k;
        proxy_busy_buffers_size 256k;
    }
}
EOF
    
    # Add hosts file entry
    print_status "Adding entry to hosts file..."
    echo "127.0.0.1 $project" >> "$hostsfile"
    
    # Restart proxy server
    print_status "Restarting proxy server..."
    docker-compose down
    docker-compose up -d --remove-orphans
    
    print_success "SSL setup complete! Please browse https://$project in your browser"
}

# Function to run project
run_project() {
    print_status "Starting project..."
    cd "../$data_dir/$projectfolder"
    
    # Update docker-compose.yml with wp_domain environment variable
    local project_path="$(pwd)"
    update_docker_compose_with_domain "$project_path" "$project"
    
    docker-compose build
    docker-compose up -d --remove-orphans
    git config core.filemode false
    chmod -R 775 src/wp-content
    chgrp -R www-data src/wp-content 2>/dev/null || true
    cd - > /dev/null
}

# Function to stop project
stop_project() {
    print_status "Stopping project..."
    cd "../$data_dir/$projectfolder"
    docker-compose down --remove-orphans
    cd - > /dev/null
}

# Function to pull latest changes
git_pull() {
    print_status "Pulling latest changes..."
    cd "../$data_dir/$projectfolder"
    git pull
    cd - > /dev/null
}

# Function to update docker-compose.yml with wp_domain environment variable
update_docker_compose_with_domain() {
    local project_path="$1"
    local domain="$2"
    
    print_status "Setting wp_domain environment variable to: $domain"
    
    local docker_compose_file="$project_path/docker-compose.yml"
    
    if [[ ! -f "$docker_compose_file" ]]; then
        print_warning "docker-compose.yml not found at $docker_compose_file"
        return 1
    fi
    
    # Backup original file
    if [[ ! -f "$docker_compose_file.backup" ]]; then
        cp "$docker_compose_file" "$docker_compose_file.backup"
        print_status "Created backup of docker-compose.yml"
    fi
    
    # Check if wp_domain is already set
    if grep -q "wp_domain=$domain" "$docker_compose_file"; then
        print_status "wp_domain already set to $domain in docker-compose.yml"
        return 0
    fi
    
    # Remove any existing wp_domain entries
    sed -i.bak "/[[:space:]]*-[[:space:]]*wp_domain=/d" "$docker_compose_file"
    
    # Find the main service and add environment variable
    local temp_file=$(mktemp)
    local in_main_service=false
    local environment_added=false
    
    while IFS= read -r line; do
        echo "$line" >> "$temp_file"
        
        # Check if we're in a service definition (not nginx or proxy)
        if [[ "$line" =~ ^[[:space:]]+[a-zA-Z][a-zA-Z0-9_-]*: ]] && ! echo "$line" | grep -q "nginx\|proxy\|redis\|mysql\|mariadb"; then
            in_main_service=true
            continue
        fi
        
        # If we're in the main service and haven't added environment yet
        if [[ "$in_main_service" == "true" && "$environment_added" == "false" ]]; then
            # Look for image: or build: to add environment before it
            if [[ "$line" =~ ^[[:space:]]+(image|build): ]]; then
                # Insert environment section before this line
                local indent=$(echo "$line" | sed 's/^\([[:space:]]*\).*/\1/')
                echo "${indent}environment:" >> "$temp_file"
                echo "${indent}  - wp_domain=$domain" >> "$temp_file"
                echo "$line" >> "$temp_file"
                environment_added=true
                continue
            # If we find an existing environment section
            elif [[ "$line" =~ ^[[:space:]]+environment: ]]; then
                echo "$line" >> "$temp_file"
                local indent=$(echo "$line" | sed 's/^\([[:space:]]*\)environment:.*/\1/')
                echo "${indent}  - wp_domain=$domain" >> "$temp_file"
                environment_added=true
                continue
            fi
        fi
        
        # Reset service flag when we hit another top-level key
        if [[ "$line" =~ ^[a-zA-Z][a-zA-Z0-9_-]*: ]] && ! [[ "$line" =~ ^[[:space:]] ]]; then
            in_main_service=false
        fi
    done < "$docker_compose_file"
    
    # Replace the original file
    mv "$temp_file" "$docker_compose_file"
    
    print_success "Updated docker-compose.yml with wp_domain=$domain"
    return 0
}

# Main logic
if [[ "$answer" = "add" || "$answer" = "restart" ]] && [[ -n "$dockerapp" ]]; then
    print_status "Adding/restarting existing project..."
    
    path="$(pwd)"
    stop_project
    
    # Retrieve WordPress version from .env file
    wp_ver=$(grep WP_VERSION "../$data_dir/$projectfolder/.env" | sed 's/.*=//')
    wp_file="wordpress-$wp_ver.tar.gz"
    
    git_pull
    download_wordpress
    
    # Temporary copy downloaded WordPress directory to build directory
    cp -rp "../$wp_dir/$wp_ver" "../$data_dir/$projectfolder/build/"
    run_project
    rm -rf "../$data_dir/$projectfolder/build/$wp_ver"
    
    # Check if project started successfully
    dockerapp=$(docker ps | grep "$appname" || true)
    if [[ -z "$dockerapp" ]]; then
        print_error "Starting the project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project"
    else
        print_status "Enabling SSL for the project..."
        enable_ssl
    fi

elif [[ "$answer" = "add" ]] && [[ -z "$dockerapp" ]]; then
    print_status "Adding new project..."
    
    print_warning "$appname app is not running. Trying to start the app."
    
    # Start proxy first
    print_status "Starting proxy server..."
    docker-compose up -d
    
    # Get branch name
    read -p "Enter Branch Name (develop/preview/main): " branch
    
    # Clone repository
    print_status "Cloning repository..."
    git clone "$cloneurl" -b "$branch" "../$data_dir/$projectfolder"
    
    # Retrieve WordPress version from .env file
    wp_ver=$(grep WP_VERSION "../$data_dir/$projectfolder/.env" | sed 's/.*=//')
    wp_file="wordpress-$wp_ver.tar.gz"
    
    git_pull
    download_wordpress
    
    # Temporary copy downloaded WordPress directory to build directory
    cp -rp "../$wp_dir/$wp_ver" "../$data_dir/$projectfolder/build/"
    run_project
    rm -rf "../$data_dir/$projectfolder/build/$wp_ver"
    
    # Check if project started successfully
    dockerapp=$(docker ps | grep "$appname" || true)
    if [[ -z "$dockerapp" ]]; then
        print_error "Starting the project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project"
    else
        print_status "Enabling SSL for the project..."
        enable_ssl
    fi

elif [[ "$answer" = "remove" ]]; then
    print_status "Removing project..."
    
    # Restore original docker-compose.yml if backup exists
    local project_path="$(pwd)/../$data_dir/$projectfolder"
    if [[ -f "$project_path/docker-compose.yml.backup" ]]; then
        print_status "Restoring original docker-compose.yml..."
        cp "$project_path/docker-compose.yml.backup" "$project_path/docker-compose.yml"
        rm -f "$project_path/docker-compose.yml.backup"
        print_success "Restored original docker-compose.yml"
    fi
    
    # Remove configuration and certificates
    print_status "Removing configuration and certificates..."
    rm -rf "./certificates/$project"
    rm -f "./conf/$project.conf"
    
    # Remove certificate from Keychain
    print_status "Removing certificate from Keychain..."
    security remove-trusted-cert -d "/Library/Keychains/System.keychain" "$project" 2>/dev/null || true
    
    # Remove hosts file entry
    print_status "Removing entry from hosts file..."
    sed -i.bak "/$project/d" "$hostsfile"
    
    # Stop project
    path="$(pwd)"
    stop_project
    
    # Restart proxy server
    print_status "Restarting proxy server..."
    docker-compose down
    docker-compose up -d --remove-orphans
    
    print_success "Successfully removed $project from your local environment"

else
    print_error "Invalid input. Answer should be either 'add', 'remove', or 'restart'"
    exit 1
fi

print_success "Script execution completed!" 