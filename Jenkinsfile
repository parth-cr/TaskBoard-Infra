// Every tool runs in its own container, so Jenkins itself only needs Docker.
// --volumes-from gives those containers the same workspace path Jenkins sees.
def tool(String image, String command, String options = '') {
    sh "docker run --rm --volumes-from taskboard-jenkins -u \$(id -u):\$(id -g) -e HOME=/tmp -w \"\$PWD\" ${options} ${image} ${command}"
}

// Posts to Slack when a webhook is configured. A Slack problem never fails the build.
def slack(String text) {
    withCredentials([string(credentialsId: 'slack-webhook', variable: 'SLACK_URL')]) {
        withEnv(["SLACK_TEXT=${text} (build #${env.BUILD_NUMBER}, http://localhost:8081/job/taskboard/${env.BUILD_NUMBER}/)"]) {
            sh '''
                set +x
                [ -n "$SLACK_URL" ] || { echo "Slack is not configured, skipping"; exit 0; }
                printf '{"text":"%s"}' "$SLACK_TEXT" |
                    curl -sS -m 10 -H 'Content-Type: application/json' --data-binary @- "$SLACK_URL" || echo "Slack message was not sent"
            '''
        }
    }
}

pipeline {
    agent any

    // The parameters and the trigger are defined with the job, in cicd/jenkins/casc.yaml

    options {
        disableConcurrentBuilds()
        timeout(time: 30, unit: 'MINUTES')
        timestamps()
        buildDiscarder(logRotator(numToKeepStr: '20'))
    }

    environment {
        NODE_IMAGE  = 'node:24.24.0-alpine'
        TOOLS_IMAGE = 'taskboard-tools'
        // Jenkins pushes through the host; the servers pull the same images as taskboard-registry:5000
        REGISTRY    = 'localhost:5001'
        TRIVY_ARGS  = '--severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 --no-progress'
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                // The git step also tells Jenkins which repository to watch for new commits
                dir('src') { git url: params.APP_REPO, branch: params.APP_REF }
                script {
                    env.IMAGE_TAG = 'git-' + sh(returnStdout: true, script: 'git -C src rev-parse --short=7 HEAD').trim() + "-b${env.BUILD_NUMBER}"
                    currentBuild.displayName = env.IMAGE_TAG
                }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Lint and unit tests') {
            steps {
                dir('src/backend') {
                    script { tool(env.NODE_IMAGE, "sh -c 'npm ci --no-fund && npm run lint && npm test -- --coverage --coverageReporters=lcov --coverageReporters=text'") }
                }
                dir('src/frontend') {
                    script { tool(env.NODE_IMAGE, "sh -c 'npm ci --no-fund && npm run lint'") }
                }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('SonarQube quality gate') {
            steps {
                withCredentials([string(credentialsId: 'sonar-token', variable: 'SONAR_TOKEN')]) {
                    dir('src') {
                        // qualitygate.wait makes the scanner itself fail when the gate fails
                        script {
                            tool('sonarsource/sonar-scanner-cli:12.5', [
                                'sonar-scanner',
                                '-Dsonar.projectKey=taskboard',
                                '-Dsonar.sources=backend/src,frontend/src',
                                '-Dsonar.tests=backend/test',
                                '-Dsonar.javascript.lcov.reportPaths=backend/coverage/lcov.info',
                                '-Dsonar.qualitygate.wait=true',
                                '-Dsonar.userHome=/tmp/sonar',
                                "-Dsonar.projectVersion=${env.IMAGE_TAG}"
                            ].join(' '), '--network taskboard-cicd -e SONAR_TOKEN -e SONAR_HOST_URL=http://taskboard-sonarqube:9000')
                        }
                    }
                }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Dependency and secret scan') {
            steps {
                script { tool(env.TOOLS_IMAGE, "trivy fs --scanners vuln,secret ${env.TRIVY_ARGS} --skip-dirs '**/node_modules' src", '-v taskboard-tools-cache:/cache') }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Build images') {
            steps {
                // The last stage is never cached, so every build picks up new security patches
                sh '''
                    for s in backend frontend; do
                        docker build --no-cache-filter runtime -f "/src/project-2/app/$s.Dockerfile" -t "$REGISTRY/taskboard-$s:$IMAGE_TAG" "src/$s"
                    done
                '''
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Image scan') {
            steps {
                script {
                    ['backend', 'frontend'].each { s ->
                        tool(env.TOOLS_IMAGE, "trivy image --scanners vuln ${env.TRIVY_ARGS} ${env.REGISTRY}/taskboard-${s}:${env.IMAGE_TAG}",
                             '-v taskboard-tools-cache:/cache --group-add $(stat -c %g /var/run/docker.sock)')
                    }
                }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Push') {
            steps {
                sh 'for s in backend frontend; do docker push -q "$REGISTRY/taskboard-$s:$IMAGE_TAG"; done'
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Deploy with Ansible') {
            steps {
                // After WSL restarts, the server containers sometimes fail to start by themselves
                sh 'docker ps -aq --filter name=taskboard-app- | xargs -r docker start'
                dir('src') {
                    script {
                        tool(env.TOOLS_IMAGE, "ansible-playbook -i /src/project-2/ansible/inventory/local.generated.yml /src/project-2/ansible/site.yml -e app_image_tag=${env.IMAGE_TAG}",
                             '-e ANSIBLE_CONFIG=/src/project-2/ansible/ansible.cfg --group-add $(stat -c %g /var/run/docker.sock)')
                    }
                }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }

        stage('Smoke test') {
            steps {
                script { tool(env.TOOLS_IMAGE, "sh -c 'curl -fsS http://taskboard-alb/api/version | grep -F ${env.IMAGE_TAG} && curl -fsS http://taskboard-alb/api/tasks'", '--network taskboard-lab') }
            }
            post { failure { script { env.FAILED_STAGE = env.STAGE_NAME } } }
        }
    }

    post {
        success {
            echo "Deployed ${env.IMAGE_TAG}: http://localhost:8088"
            slack(":white_check_mark: Deployed ${currentBuild.displayName}")
        }
        failure {
            echo 'Pipeline stopped. Nothing after the failed stage ran.'
            slack(":x: Failed at '${env.FAILED_STAGE ?: 'unknown stage'}': ${currentBuild.displayName}")
        }
    }
}
