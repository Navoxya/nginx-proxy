#! /bin/bash

data_dir="projects"
wp_dir="wordpress-versions"
hostsfile=/etc/hosts

#Do not edit beyond ths line
####################################################################################
####################################################################################

echo "Login to the Image repository"
aws ecr get-login-password --region ap-southeast-1 | docker login --username AWS --password-stdin 085813410481.dkr.ecr.ap-southeast-1.amazonaws.com

# Reading project name and the app name
echo "Enter The Domain Name of the site to Add/Remove (ex:- local.emarketingeye.com)":
read project
echo "Enter Git Clone URL(SSH)"
read cloneurl

guiuser=$(env | grep SUDO_USER | sed 's/SUDO_USER=//g')

mkdir ../$data_dir
chown -R $guiuser:$guiuser ../$data_dir

#Remove everything before '/' in the clone url and remove '.git' part from the URL to get the project folder name
projectfolder=$cloneurl
projectfolder="sed 's@.*/@@' $projectfolder"
projectfolder=$(echo $projectfolder | sed 's@.*/@@' | sed 's/\.[^.]*$//g')
projectfolder="$projectfolder"
echo "Project Folder: $projectfolder"

#Replace every occurance of '.' from '-' from the project folder to determine appname
appname=$(echo $projectfolder | sed 's/\./-/g')

# Check if the app is running
dockerapp=$(docker ps | grep $appname)
dockerappfiltered=$(docker ps -f name="$appname" --format '{{.Names}}')
echo "Docker App: $dockerappfiltered"

echo 'Do you want to "add" a website or to "remove" a website from your local environment or "restart" a running app?  (add/remove/restart)'
read answer

function download-wordpress {
	# Download wordpress file if not exists
	mkdir ../$wp_dir/$wp_ver -p

	if [ -f "../$wp_dir/$wp_file" ]; then
	    echo "$wp_file exists."
	else
	    wget https://wordpress.org/$wp_file -O ../$wp_dir/$wp_file
	fi

	tar -xzf ../$wp_dir/$wp_file --strip-components=1 --directory ../$wp_dir/$wp_ver
	chown -R $guiuser:$guiuser ../$wp_dir
	rm -rf ../$data_dir/$projectfolder/src/wp-content/themes/twenty*
	cp -rp ../$wp_dir/$wp_ver/wp-content/* ../$data_dir/$projectfolder/src/wp-content/
}

function enable-ssl {
	# Create SSL Certificate
	echo 'Updating openssl.cnf file'
	mkdir ./certificates/$project
	docker run --rm -v $(pwd)/certificates:/work -it nginx /bin/bash -c "sed -i 's/DNS.1.*/DNS.1 = $project/g' /work/openssl.cnf && sed -i 's/DNS.2.*/DNS.2 = *.$project/g' /work/openssl.cnf"

	echo 'Creating the Certificate.....'
	docker run --rm -v $(pwd)/certificates:/work -it nginx /bin/bash -c "openssl genrsa -out /work/$project/$project.key 2048 && openssl req -subj '/CN=$project' -new -sha256 -key /work/$project/$project.key -out /work/$project/$project.csr -config /work/openssl.cnf && openssl x509 -req -days 3650 -in /work/$project/$project.csr -signkey /work/$project/$project.key -out /work/$project/$project.crt -extensions v3_req -extfile /work/openssl.cnf"
	echo 'SSL Keays Genarated!'

	#Give GUI user permission to the certificates
	chown -R $guiuser:$guiuser $path/certificates/$project

	#Import previously created certificate to the trusted root certificate store
	apt-get -y install libnss3-tools
	runuser -l $guiuser -c "certutil -d sql:/home/$guiuser/.pki/nssdb -A -t P,, -n $project -i $path/certificates/$project/$project.crt"
	runuser -l $guiuser -c "certutil -d sql:/home/$guiuser/.pki/nssdb -L"

	# Create Nginx conf file restart the proxy
	echo 'Creating Nginx conf'
	touch ./conf/$project.conf
	cat << 'EOF' >./conf/$project.conf
server {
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
}
EOF

	# Replace local.example.com from the project name
	sed -i 's|server_name local.example.com|server_name '$project'|g' ./conf/$project.conf
	sed -i 's|/etc/nginx/certificates/local.example.com/local.example.com.crt|/etc/nginx/certificates/'$project'/'$project'.crt|g' ./conf/$project.conf
	sed -i 's|/etc/nginx/certificates/local.example.com/local.example.com.key|/etc/nginx/certificates/'$project'/'$project'.key|g' ./conf/$project.conf
	sed -i 's|example|'$appname'|g' ./conf/$project.conf

	# Add hosts file entry
	sed -i '/'$project'/d' $hostsfile
	echo 127.0.0.1 $project >> $hostsfile

	echo 'Restarting the proxy server'
	docker-compose down
	docker-compose up -d --remove-orphans
	echo "Success! Please browse https://$project on browser"
}

function run-project {
	cd ../$data_dir/$projectfolder
	docker-compose build
	docker-compose up -d --remove-orphans
	git config core.filemode false
	chmod -R 775 src/wp-content
	chgrp -R www-data src/wp-content
	cd $path
}

function stop-project {
	cd ../$data_dir/$projectfolder
	docker-compose down --remove-orphans
	cd $path
}

function git-pull {
	runuser -l $guiuser -c "cd $path/../$data_dir/$projectfolder && git pull"
	cd $path
}


# If the answer is add and the app also running
if [[ "$answer" = "add" || "$answer" = "restart" ]] && [ ! -z "$dockerapp" ]; then
	path="$(pwd)"
	stop-project

	#Retrieve Wordpress Version from the .env file
	wp_ver=$(cat ../$data_dir/$projectfolder/.env | grep WP_VERSION | sed 's/.*=//')
	wp_file="wordpress-$wp_ver.tar.gz"

	path="$(pwd)"
	git-pull
	download-wordpress

	#Temporary copy downloaded wordpress directory to the build directory of the project and then delete
	cp -rp ../$wp_dir/$wp_ver ../$data_dir/$projectfolder/build/
	run-project
	rm -rf ../$data_dir/$projectfolder/build/$wp_ver

	dockerapp=$(docker ps | grep $appname)
		if [ -z "$dockerapp" ]; then
			echo "Starting the Project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project"
		else
			echo "Enabling SSL for the project..."
			enable-ssl
		fi

# If the answer is add and the app is not running
elif [ "$answer" = "add" ] && [ -z "$dockerapp" ]; then

	echo "Error! $appname app is not running. Trying to start the app. If fails, Please go to the $projectfolder folder and run 'docker compose up  -d' and re-run this script"

	echo "Starting the Project...."
	#ssh-agent bash -c "ssh-add /home/$guiuser/.ssh/id_rsa; git clone $cloneurl -b $branch ../$data_dir/$projectfolder"
	docker-compose up -d

	echo "Enter Branch Name (develop/preview/main)"
	read branch
	path="$(pwd)"
	runuser -l $guiuser -c "git clone $cloneurl -b $branch $path/../$data_dir/$projectfolder"

	#Retrieve Wordpress Version from the .env file
	wp_ver=$(cat ../$data_dir/$projectfolder/.env | grep WP_VERSION | sed 's/.*=//')
	wp_file="wordpress-$wp_ver.tar.gz"

	git-pull
	download-wordpress

	#Temporary copy downloaded wordpress directory to the build directory of the project and then delete
	cp -rp ../$wp_dir/$wp_ver ../$data_dir/$projectfolder/build/
	run-project
	rm -rf ../$data_dir/$projectfolder/build/$wp_ver

	dockerapp=$(docker ps | grep $appname)
		if [ -z "$dockerapp" ]; then
			echo "Starting the Project failed. Make sure the $projectfolder exists and manually run 'docker compose up' for the project"
		else
			echo "Enabling SSL for the project..."
			enable-ssl
		fi

# If the answer is remove
elif [ "$answer" = "remove" ]; then

	# Removing the conf and certificates
	echo 'Removing the conf and certificates'
	rm -rf ./certificates/$project
	rm -rf ./conf/$project.conf
	runuser -l $guiuser -c "certutil -D -d sql:/home/$guiuser/.pki/nssdb -n $project"

	# Remove hosts file entry
	sed -i '/'$project'/d' $hostsfile
	path="$(pwd)"
	stop-project
	echo 'Restarting the proxy server'

	docker-compose down
	docker-compose up -d --remove-orphans
	echo "Success!"

else
	echo "No Proper input recieved. Answer should be either add or remove"
fi
