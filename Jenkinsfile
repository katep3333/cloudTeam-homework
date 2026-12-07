// One-click pipeline: tfstate backend -> Terraform -> image -> Karpenter/KEDA/ScaledJob -> E2E message test.
//
// Jenkins prerequisites (full setup: docs/JENKINS_SETUP.md):
//   * Agent tools: az, terraform, helm, kubectl, docker (or BUILD_MODE=acr), python3, git
//   * Plugins: Pipeline, Git, Credentials Binding, Azure Credentials (azureServicePrincipal binding)
//   * Credential id "azure-sp": Azure Service Principal (Owner, or Contributor + User Access Administrator
//     on the subscription - Terraform creates role assignments)

// Terraform's azurerm provider AND backend authenticate with these ARM_* variables
// (the az CLI login is used by az/helm/kubectl steps). Prepended to every sh step that runs terraform.
def ARM = '''
  export ARM_CLIENT_ID="$AZURE_CLIENT_ID" ARM_CLIENT_SECRET="$AZURE_CLIENT_SECRET"
  export ARM_TENANT_ID="$AZURE_TENANT_ID" ARM_SUBSCRIPTION_ID="$AZURE_SUBSCRIPTION_ID"
'''

pipeline {
  agent any

  options {
    timestamps()
    disableConcurrentBuilds()      // never two applies on the same state
    timeout(time: 90, unit: 'MINUTES')
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  parameters {
    choice(name: 'ACTION', choices: ['deploy', 'test', 'destroy'],
           description: 'deploy = full one-click flow | test = only send MESSAGE_COUNT message(s) to the already-deployed env and verify the blobs | destroy = terraform destroy')
    string(name: 'ENVIRONMENT', defaultValue: 'test', description: 'Lowercase env name; goes into resource names and the state key')
    string(name: 'TFSTATE_LOCATION', defaultValue: 'swedencentral', description: 'Region for the tfstate backend if it must be created')
    booleanParam(name: 'AUTO_APPROVE', defaultValue: false, description: 'Skip the manual approval after terraform plan')
    choice(name: 'BUILD_MODE', choices: ['docker', 'acr'], description: 'docker = build on agent + push; acr = az acr build (no docker on agent)')
    string(name: 'KEDA_VERSION', defaultValue: '', description: 'Pin KEDA helm chart version (empty = latest)')
    booleanParam(name: 'RUN_E2E_TEST', defaultValue: true, description: 'Send the test message and verify the blob')
    string(name: 'TEST_MESSAGE', defaultValue: 'I want to be in CloudTeam :)', description: 'Message sent to the queue at the end')
    string(name: 'MESSAGE_COUNT', defaultValue: '1', description: '1 = the exact TEST_MESSAGE; N>1 = N messages with a unique suffix each (shows KEDA running N Jobs in parallel). Max 50')
  }

  environment {
    TF_IN_AUTOMATION = 'true'
    TF_INPUT         = '0'
    TF_DIR           = 'Terraform'
    STATE_KEY        = "cloudteam-${params.ENVIRONMENT}.tfstate"
  }

  stages {

    stage('Checkout') {
      steps {
        checkout scm
        script {
          if (!(params.MESSAGE_COUNT ==~ /\d+/) || params.MESSAGE_COUNT.toInteger() < 1 || params.MESSAGE_COUNT.toInteger() > 50) {
            error "MESSAGE_COUNT must be a whole number between 1 and 50 (got '${params.MESSAGE_COUNT}')"
          }
        }
      }
    }

    stage('Azure login') {
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          sh '''
            az login --service-principal -u "$AZURE_CLIENT_ID" -p "$AZURE_CLIENT_SECRET" --tenant "$AZURE_TENANT_ID" -o none
            az account set --subscription "$AZURE_SUBSCRIPTION_ID"
            az account show --query "{subscription:name, user:user.name}" -o table
          '''
        }
      }
    }

    stage('Bootstrap tfstate backend') {
      when { expression { params.ACTION != 'test' } }
      steps {
        sh 'bash scripts/bootstrap-backend.sh "$TF_DIR/backend.hcl" "$TFSTATE_LOCATION"'
      }
    }

    stage('Terraform init & validate') {
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          sh ARM + '''
            terraform -chdir="$TF_DIR" init -reconfigure -backend-config=backend.hcl -backend-config="key=$STATE_KEY"
            terraform -chdir="$TF_DIR" fmt -check -recursive || echo "WARN: run terraform fmt -recursive locally"
            terraform -chdir="$TF_DIR" validate
          '''
        }
      }
    }

    stage('Terraform plan') {
      when { expression { params.ACTION != 'test' } }
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          sh ARM + '''
            DESTROY_FLAG=""; [ "$ACTION" = "destroy" ] && DESTROY_FLAG="-destroy"
            terraform -chdir="$TF_DIR" plan $DESTROY_FLAG \
              -var "subscription_id=$AZURE_SUBSCRIPTION_ID" \
              -var "environment=$ENVIRONMENT" \
              -out=tfplan
            terraform -chdir="$TF_DIR" show -no-color tfplan > tfplan.txt
          '''
        }
        archiveArtifacts artifacts: 'tfplan.txt', allowEmptyArchive: true
      }
    }

    stage('Approval') {
      when { expression { params.ACTION != 'test' && !params.AUTO_APPROVE } }
      steps {
        timeout(time: 30, unit: 'MINUTES') {
          input message: "Apply terraform ${params.ACTION} for '${params.ENVIRONMENT}'? (plan archived as tfplan.txt)", ok: 'Apply'
        }
      }
    }

    stage('Terraform apply') {
      when { expression { params.ACTION != 'test' } }
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          sh ARM + '''
            terraform -chdir="$TF_DIR" apply -auto-approve tfplan
          '''
        }
      }
    }

    stage('Build & push image') {
      when { expression { params.ACTION == 'deploy' } }
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          sh ARM + '''
            export IMAGE_TAG="${BUILD_NUMBER}-$(git rev-parse --short HEAD)"
            export BUILD_MODE="$BUILD_MODE"
            bash scripts/build-push.sh
          '''
        }
      }
    }

    stage('Karpenter NodePool + KEDA + ScaledJob') {
      when { expression { params.ACTION == 'deploy' } }
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          sh ARM + 'bash scripts/deploy-cluster.sh'
        }
      }
    }

    stage('E2E: send message(s) & verify blob(s)') {
      when { expression { params.ACTION == 'test' || (params.ACTION == 'deploy' && params.RUN_E2E_TEST) } }
      steps {
        withCredentials([azureServicePrincipal('azure-sp')]) {
          // DefaultAzureCredential picks up AZURE_CLIENT_ID/SECRET/TENANT_ID from the binding
          sh ARM + '''
            python3 -m venv .venv-ci
            . .venv-ci/bin/activate
            pip install -q -r scripts/requirements.txt
            TF="terraform -chdir=$TF_DIR output -raw"

            # test mode: fail fast with a clear message if the environment was never deployed
            if [ "$ACTION" = "test" ]; then
              az aks get-credentials -g "$($TF resource_group_name)" -n "$($TF aks_cluster_name)" --admin --overwrite-existing \
                || { echo "ERROR: no cluster found - run ACTION=deploy first"; exit 1; }
              kubectl -n "$($TF app_namespace)" get scaledjob message-worker \
                || { echo "ERROR: ScaledJob not deployed - run ACTION=deploy first"; exit 1; }
            fi

            python scripts/e2e_test.py \
              --namespace   "$($TF servicebus_fqdn)" \
              --queue       "$($TF servicebus_queue_name)" \
              --account-url "$($TF primary_blob_endpoint)" \
              --container   "$($TF storage_container_name)" \
              --message     "$TEST_MESSAGE" \
              --count       "$MESSAGE_COUNT" \
              --timeout 900
          '''
        }
      }
    }
  }

  post {
    failure {
      // best-effort diagnostics, never fail the post step
      sh '''
        kubectl -n cloudteam get scaledjob,jobs,pods -o wide 2>/dev/null || true
        kubectl get nodepools,nodeclaims 2>/dev/null || true
        kubectl -n keda logs deploy/keda-operator --tail=50 2>/dev/null || true
      '''
    }
    always {
      sh 'az logout || true; rm -f image.env'
    }
  }
}
