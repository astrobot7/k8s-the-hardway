#!/usr/bin/env bash

set -e
set -o pipefail

CERT_DIR="./config/certs"
KUBE_CONF_PATH="./config/kube"
CONFIG_DIR="./config"
VAGRANT_BIN=$(which vagrant)

function vagrant() {
	cd vagrant
	"${VAGRANT_BIN}" "$@"
	cd -
}

function setup_ca_certs() {
	openssl genrsa -out "${CERT_DIR}/ca.key" 4096
	openssl req -x509 -new -sha512 -noenc \
    -key "${CERT_DIR}/ca.key" -days 3653 \
    -config "${CONFIG_DIR}/ca.conf" \
    -out "${CERT_DIR}/ca.crt"
}

mkdir -p "${CERT_DIR}"
if [[ ! -f "${CERT_DIR}/ca.crt" ]]; then
	setup_ca_certs
fi

function generate_node_certs() {
	certs=(
		"admin" "node-0" "node-1"
		"kube-proxy" "kube-scheduler"
		"kube-controller-manager"
		"kube-api-server"
		"service-accounts"
	)

	for i in ${certs[*]}; do
		openssl genrsa -out "${CERT_DIR}/${i}.key" 4096

		openssl req -new -key "${CERT_DIR}/${i}.key" -sha256 \
			-config "${CONFIG_DIR}/ca.conf" -section ${i} \
			-out "${CERT_DIR}/${i}.csr"

		openssl x509 -req -days 3653 -in "${CERT_DIR}/${i}.csr" \
			-copy_extensions copyall \
			-sha256 -CA "${CERT_DIR}/ca.crt" \
			-CAkey "${CERT_DIR}/ca.key" \
			-CAcreateserial \
			-out "${CERT_DIR}/${i}.crt"
	done
}

if [[ ! -f "${CERT_DIR}/service-accounts.crt" ]]; then
	generate_node_certs
fi

# Usage: generate_kube_conf /path/to/kubeconfig remote_url user /path/to/ca/file /path/to/client/cert /path/to/client/key
function generate_kube_conf() {
	local out=$1
	local url=$2
	local user=$3
	local ca_path=$4
	local client_cert=$5
	local client_key=$6

	kubectl config set-cluster kubernetes-the-hard-way \
      --certificate-authority="$ca_path" \
      --embed-certs=true \
      --server="$url" \
      --kubeconfig="$out"
  
    kubectl config set-credentials "${user}" \
      --client-certificate="${client_cert}" \
      --client-key="${client_key}" \
      --embed-certs=true \
      --kubeconfig="$out"
  
    kubectl config set-context default \
      --cluster=kubernetes-the-hard-way \
      --user=${user} \
      --kubeconfig="${out}"
  
    kubectl config use-context default \
      --kubeconfig="${out}"
}

function gen_node_kube_configs() {
  for host in node-0 node-1; do
		generate_kube_conf "${KUBE_CONF_PATH}/${host}.kubeconfig" "https://server.kubernetes.local:6443" \
			"system:node:${host}" "${CERT_DIR}/ca.crt" "${CERT_DIR}/${host}.crt" "${CERT_DIR}/${host}.key"
  done
}

function gen_control_plane_kube_configs() {
	for component in kube-proxy kube-controller-manager kube-scheduler; do
		generate_kube_conf "${KUBE_CONF_PATH}/${component}.kubeconfig" "https://server.kubernetes.local:6443" \
			"system:node:${component}" "${CERT_DIR}/ca.crt" "${CERT_DIR}/${component}.crt" "${CERT_DIR}/${component}.key"
	done
	generate_kube_conf "${KUBE_CONF_PATH}/admin.kubeconfig" "https://127.0.0.1:6443" \
		"admin" "${CERT_DIR}/ca.crt" "${CERT_DIR}/admin.crt" "${CERT_DIR}/admin.key"
}


function install_kubectl() {
	curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
	mv kubectl ~/.local/bin/kubectl
	chmod +x ~/.local/bin/kubectl
}

if ! command -v kubectl; then
	install_kubectl
fi

if [[ ! -f "${KUBE_CONF_PATH}/node-1.kubeconfig" ]]; then
	gen_node_kube_configs
fi

if [[ ! -f "$KUBE_CONF_PATH/admin.kubeconfig" ]]; then
	gen_control_plane_kube_configs
fi

function gen_data_encryption() {
	export ENCRYPTION_KEY=$(head -c 32 /dev/urandom | base64)
	envsubst < config/encryption-config.yaml \
  > /tmp/encryption-config.yaml
	mv /tmp/encryption-config.yaml config/encryption-config.yaml
}

if grep ENCRYPTION_KEY config/encryption-config.yaml; then
	gen_data_encryption
fi

function download_files() {
	ARCH="amd64"
	mkdir -p downloads
	declare -a urls=(https://dl.k8s.io/v1.32.3/bin/linux/amd64/kubectl
https://dl.k8s.io/v1.32.3/bin/linux/amd64/kube-apiserver
https://dl.k8s.io/v1.32.3/bin/linux/amd64/kube-controller-manager
https://dl.k8s.io/v1.32.3/bin/linux/amd64/kube-scheduler
https://dl.k8s.io/v1.32.3/bin/linux/amd64/kube-proxy
https://dl.k8s.io/v1.32.3/bin/linux/amd64/kubelet
https://github.com/kubernetes-sigs/cri-tools/releases/download/v1.32.0/crictl-v1.32.0-linux-amd64.tar.gz
https://github.com/opencontainers/runc/releases/download/v1.3.0-rc.1/runc.amd64
https://github.com/containernetworking/plugins/releases/download/v1.6.2/cni-plugins-linux-amd64-v1.6.2.tgz
https://github.com/containerd/containerd/releases/download/v2.1.0-beta.0/containerd-2.1.0-beta.0-linux-amd64.tar.gz
https://github.com/etcd-io/etcd/releases/download/v3.6.0-rc.3/etcd-v3.6.0-rc.3-linux-amd64.tar.gz
)
	for url in ${urls[@]}; do
		wget -q --show-progress \
			--https-only \
			--timestamping \
			-P downloads \
			$url
	done

	mkdir -p downloads/{client,cni-plugins,controller,worker}
  tar -xvf downloads/crictl-v1.32.0-linux-${ARCH}.tar.gz \
    -C downloads/worker/
  tar -xvf downloads/containerd-2.1.0-beta.0-linux-${ARCH}.tar.gz \
    --strip-components 1 \
    -C downloads/worker/
  tar -xvf downloads/cni-plugins-linux-${ARCH}-v1.6.2.tgz \
    -C downloads/cni-plugins/
  tar -xvf downloads/etcd-v3.6.0-rc.3-linux-${ARCH}.tar.gz \
    -C downloads/ \
    --strip-components 1 \
    etcd-v3.6.0-rc.3-linux-${ARCH}/etcdctl \
    etcd-v3.6.0-rc.3-linux-${ARCH}/etcd
  mv downloads/{etcdctl,kubectl} downloads/client/
  mv downloads/{etcd,kube-apiserver,kube-controller-manager,kube-scheduler} \
    downloads/controller/
  mv downloads/{kubelet,kube-proxy} downloads/worker/
  mv downloads/runc.${ARCH} downloads/worker/runc

	rm -rf downloads/*gz
	chmod +x downloads/{client,cni-plugins,controller,worker}/*
}

if [[ ! -f downloads/controller/etcd ]]; then
	download_files
fi


function setup_remote_machines() {
	for HOST in node-0 node-1; do
		mkdir -p "config/$HOST"
		SUBNET=$(grep ${HOST} machines.txt | cut -d " " -f 4)
		sed "s|SUBNET|$SUBNET|g" \
			config/10-bridge.conf > config/$HOST/10-bridge.conf
		sed "s|SUBNET|$SUBNET|g" \
			config/kubelet-config.yaml > config/$HOST/kubelet-config.yaml
	done

	truncate -s 0 hosts
	while read IP FQDN HOST SUBNET; do
    ENTRY="${IP} ${FQDN} ${HOST}"
    echo $ENTRY >> config/hosts
	done < machines.txt

	cat hosts | sudo tee -a /etc/hosts
}

function get_k8s_nodes() {
	vagrant ssh server -c "kubectl get nodes --kubeconfig /tmp/admin.kubeconfig" 2>/dev/null || true
}

num_nodes=$(get_k8s_nodes | grep Ready || true | wc -l | tr -d ' ')
if [[ "$num_nodes" -lt 2 ]];then
	setup_remote_machines
	vagrant up
fi

function setup_kubectl() {
	kubectl config set-cluster kubernetes-the-hard-way \
    --certificate-authority=${CERT_DIR}/ca.crt \
    --embed-certs=true \
    --server=https://server.kubernetes.local:6443

  kubectl config set-credentials admin \
    --client-certificate=${CERT_DIR}/admin.crt \
    --client-key=${CERT_DIR}/admin.key

  kubectl config set-context kubernetes-the-hard-way \
    --cluster=kubernetes-the-hard-way \
    --user=admin

  kubectl config use-context kubernetes-the-hard-way
}

if kubectl config get-contexts | grep --invert-match kubernetes-the-hard-way ; then
	setup_kubectl
fi


function setup_networking() {
	SERVER_IP=$(grep server machines.txt | cut -d " " -f 1)
  NODE_0_IP=$(grep node-0 machines.txt | cut -d " " -f 1)
  NODE_0_SUBNET=$(grep node-0 machines.txt | cut -d " " -f 4)
  NODE_1_IP=$(grep node-1 machines.txt | cut -d " " -f 1)
  NODE_1_SUBNET=$(grep node-1 machines.txt | cut -d " " -f 4)

	vagrant ssh server -c "sudo ip route add ${NODE_0_SUBNET} via ${NODE_0_IP}"
	vagrant ssh server -c "sudo ip route add ${NODE_1_SUBNET} via ${NODE_1_IP}"

	vagrant ssh node-0 -c "sudo ip route add ${NODE_1_SUBNET} via ${NODE_1_IP}"
	vagrant ssh node-1 -c "sudo ip route add ${NODE_0_SUBNET} via ${NODE_0_IP}"
}

function install_coredns() {
	helm repo add coredns https://coredns.github.io/helm
	helm --namespace=kube-system install coredns coredns/coredns --set service.clusterIP=10.32.0.10
}

setup_networking
install_coredns
