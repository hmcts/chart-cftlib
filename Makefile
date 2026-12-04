.DEFAULT_GOAL := all
CHART := cftlib
RELEASE := chart-${CHART}-release
NAMESPACE := chart-tests
ACR := hmctspublic
ACR_SUBSCRIPTION := DCD-CFTAPPS-DEV
AKS_RESOURCE_GROUP := cft-preview-00-rg
AKS_CLUSTER := cft-preview-00-aks

setup:
	az account set --subscription ${ACR_SUBSCRIPTION}
	az configure --defaults acr=${ACR}
	az aks get-credentials --resource-group ${AKS_RESOURCE_GROUP} --name ${AKS_CLUSTER}

clean:
	-helm uninstall ${RELEASE} -n ${NAMESPACE}

lint:
	helm lint ${CHART} -f ci-values.yaml
	helm lint ${CHART} -f ci-values-minimal.yaml

template:
	helm template ${CHART} -f ci-values.yaml
	helm template ${CHART} -f ci-values-minimal.yaml

deploy:
	helm install ${RELEASE} ${CHART} --namespace ${NAMESPACE} -f ci-values.yaml --wait --timeout 120s

dry-run:
	helm dependency update ${CHART}
	helm install ${RELEASE} ${CHART} --namespace ${NAMESPACE} -f ci-values.yaml --dry-run --debug

all: setup clean lint deploy

.PHONY: setup clean lint template deploy dry-run all
