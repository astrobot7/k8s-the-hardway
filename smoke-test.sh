#!/usr/bin/env bash
# Smoke tests mentioned in https://github.com/kelseyhightower/kubernetes-the-hard-way/blob/master/docs/12-smoke-test.md

VAGRANT_BIN=$(which vagrant)
function vagrant() {
	cd vagrant
	"${VAGRANT_BIN}" "$@"
	cd -
}

function cleanup() {
	kubectl delete secret kubernetes-the-hard-way || true
	kubectl delete deployment nginx || true
	pkill kubectl || true
	kubectl delete svc nginx || true
}

trap "cleanup" EXIT SIGINT SIGTERM

echo "[1/8] Creating a Generic Secret"
kubectl create secret generic kubernetes-the-hard-way \
  --from-literal="mykey=mydata" || true

echo "[2/8] Checking if Hexdump of secret stored in etcd"
vagrant ssh server -c "etcdctl get /registry/secrets/default/kubernetes-the-hard-way | hexdump -C"

echo "[3/8] Creating an nginx deployment"
kubectl create deployment nginx \
  --image=nginx:latest || true

echo "[4/8] Waiting till the nginx pod is up and Running"
kubectl wait --for=condition=Ready pod -l app=nginx

POD_NAME=$(kubectl get pods -l app=nginx \
  -o jsonpath="{.items[0].metadata.name}")

kubectl port-forward $POD_NAME 8080:80 2>/dev/null 1>/dev/null &

echo "[5/8] Checking if port-forwarding to the pod is working"
connected="false"
while [[ "$connected" == "false" ]]; do
	curl --head http://127.0.0.1:8080
	if [[ "$?" -eq 0 ]]; then
		connected="true"
	else
		sleep 30
	fi
done

echo "[6/8] Checking if logs are getting generated correctly"
kubectl logs $POD_NAME | grep 200
if [[ "$?" -ne 0 ]]; then
	echo "Logs didn't get generated sucessfully"
	exit 1
fi

echo "[7/8] Checking if kubectl exec is working"
if ! kubectl exec -ti $POD_NAME -- nginx -v; then
	echo "Failed to run kubectl exec"
fi

echo "[8/8] Checking if service networking is working"
kubectl expose deployment nginx \
  --port 80 --type NodePort

NODE_PORT=$(kubectl get svc nginx \
  --output=jsonpath='{range .spec.ports[0]}{.nodePort}')

NODE_NAME=$(kubectl get pods \
  -l app=nginx \
  -o jsonpath="{.items[0].spec.nodeName}")

connected="false"
while [[ "$connected" == "false" ]]; do
	curl -I http://${NODE_NAME}:${NODE_PORT}
	if [[ "$?" -eq 0 ]]; then
		connected="true"
	else
		sleep 30
	fi
done


