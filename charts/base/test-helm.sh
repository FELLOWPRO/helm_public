#!/bin/bash

# Helm Chart Testing Script
# Tests various configurations to ensure templates work correctly

set -e  # Exit on first error

echo "================================"
echo "Helm Chart Comprehensive Testing"
echo "================================"

CHART_DIR="$(cd "$(dirname "$0")" && pwd)"
TEST_VALUES_DIR="$CHART_DIR/test-values"
FAILED_TESTS=0
PASSED_TESTS=0

# Function to run a test
run_test() {
    local test_name=$1
    local values_file=$2
    local should_fail=${3:-false}

    echo ""
    echo "Test: $test_name"
    echo "Values: $values_file"
    echo "----------------------------------------"

    if [ "$should_fail" = "true" ]; then
        if helm template test "$CHART_DIR" --set image.tag=test -f "$values_file" > /dev/null 2>&1; then
            echo "❌ FAILED: Expected template to fail but it succeeded"
            FAILED_TESTS=$((FAILED_TESTS+1))
            return 1
        else
            echo "✅ PASSED: Template failed as expected"
            PASSED_TESTS=$((PASSED_TESTS+1))
            return 0
        fi
    else
        if output=$(helm template test "$CHART_DIR" --set image.tag=test -f "$values_file" 2>&1); then
            echo "✅ PASSED: Template rendered successfully"

            # Additional checks for specific tests
            case $test_name in
                "No ingress defined")
                    if echo "$output" | grep -q "kind: Ingress"; then
                        echo "❌ FAILED: Ingress should not be created"
                        FAILED_TESTS=$((FAILED_TESTS+1))
                        return 1
                    fi
                    ;;
                "Ingress disabled")
                    if echo "$output" | grep -q "kind: Ingress"; then
                        echo "❌ FAILED: Ingress should not be created when disabled"
                        FAILED_TESTS=$((FAILED_TESTS+1))
                        return 1
                    fi
                    ;;
                "Multiple ingresses")
                    ingress_count=$(echo "$output" | grep -c "kind: Ingress" || true)
                    if [ "$ingress_count" -ne 2 ]; then
                        echo "❌ FAILED: Expected 2 ingresses, got $ingress_count"
                        FAILED_TESTS=$((FAILED_TESTS+1))
                        return 1
                    fi
                    ;;
                "Service without enabled")
                    if ! echo "$output" | grep -q "kind: Service"; then
                        echo "❌ FAILED: Service should be created when enabled key is missing"
                        FAILED_TESTS=$((FAILED_TESTS+1))
                        return 1
                    fi
                    ;;
            esac

            PASSED_TESTS=$((PASSED_TESTS+1))
            return 0
        else
            echo "❌ FAILED: Template rendering failed"
            echo "Error: $output"
            FAILED_TESTS=$((FAILED_TESTS+1))
            return 1
        fi
    fi
}

# Run helm lint first
echo "Running helm lint..."
if helm lint "$CHART_DIR" > /dev/null 2>&1; then
    echo "✅ Helm lint passed"
else
    echo "❌ Helm lint failed"
    exit 1
fi

# Test 1: No ingress defined
run_test "No ingress defined" "$TEST_VALUES_DIR/1-no-ingress.yaml"

# Test 2: Ingress explicitly disabled
run_test "Ingress disabled" "$TEST_VALUES_DIR/2-ingress-disabled.yaml"

# Test 3: Single ingress as map
run_test "Single ingress" "$TEST_VALUES_DIR/3-ingress-single.yaml"

# Test 4: Multiple ingresses as list
run_test "Multiple ingresses" "$TEST_VALUES_DIR/4-ingress-list.yaml"

# Test 5: Old ingress format (serviceName/servicePort)
run_test "Old ingress format" "$TEST_VALUES_DIR/5-old-ingress-format.yaml"

# Test 6: Service as list
run_test "Service as list" "$TEST_VALUES_DIR/6-service-list.yaml"

# Test 7: No service defined
run_test "No service defined" "$TEST_VALUES_DIR/7-no-service.yaml"

# Test 8: Service without enabled key
run_test "Service without enabled" "$TEST_VALUES_DIR/8-service-no-enabled.yaml"

# Test with --set flags
echo ""
echo "Test: Using --set flags"
echo "----------------------------------------"
if helm template test "$CHART_DIR" --set image.tag=test --set ingress.enabled=false --set service.enabled=true > /dev/null 2>&1; then
    echo "✅ PASSED: --set flags work correctly"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: --set flags failed"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test with empty values
echo ""
echo "Test: Empty values file"
echo "----------------------------------------"
if helm template test "$CHART_DIR" --set image.tag=test > /dev/null 2>&1; then
    echo "✅ PASSED: Works with default values"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: Failed with default values"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test: main image.tag is required (no chart default)
echo ""
echo "Test: Missing image.tag fails with a clear message"
echo "----------------------------------------"
if err=$(helm template test "$CHART_DIR" 2>&1); then
    echo "❌ FAILED: Expected template to fail without image.tag"
    FAILED_TESTS=$((FAILED_TESTS+1))
elif echo "$err" | grep -q "image.tag is required"; then
    echo "✅ PASSED: Fails with 'image.tag is required'"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: Wrong error: $err"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test 9: Multi-release deployment (unique ConfigMap names)
echo ""
echo "Test: Multi-release deployment (unique ConfigMaps)"
echo "----------------------------------------"
output1=$(helm template api "$CHART_DIR" --set image.tag=test -f "$TEST_VALUES_DIR/9-multi-release.yaml" 2>&1)
output2=$(helm template api-celery "$CHART_DIR" --set image.tag=test -f "$TEST_VALUES_DIR/9-multi-release.yaml" 2>&1)

if echo "$output1" | grep -q "name: api-base-debug"; then
    if echo "$output2" | grep -q "name: api-celery-base-debug"; then
        echo "✅ PASSED: Each release has unique ConfigMap name"
        PASSED_TESTS=$((PASSED_TESTS+1))
    else
        echo "❌ FAILED: Second release ConfigMap not unique"
        FAILED_TESTS=$((FAILED_TESTS+1))
    fi
else
    echo "❌ FAILED: First release ConfigMap not using release name"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test 10: replicas ownership (autoscaling.enabled / autoscaling.external)
echo ""
echo "Test: spec.replicas only when no autoscaler owns the count"
echo "----------------------------------------"
r_default=$(helm template t "$CHART_DIR" --set image.tag=test --set replicaCount=3 -s templates/deployment.yaml 2>&1 || true)
r_external=$(helm template t "$CHART_DIR" --set image.tag=test --set replicaCount=3 --set autoscaling.external=true 2>&1 || true)
r_hpa=$(helm template t "$CHART_DIR" --set image.tag=test --set replicaCount=3 --set autoscaling.enabled=true 2>&1 || true)
if echo "$r_default" | grep -q "^  replicas: 3$" \
   && ! echo "$r_external" | grep -q "replicas:" \
   && ! echo "$r_external" | grep -q "kind: HorizontalPodAutoscaler" \
   && echo "$r_external" | grep -q "kind: Deployment" \
   && ! echo "$r_hpa" | grep -q "^  replicas:" \
   && echo "$r_hpa" | grep -q "kind: HorizontalPodAutoscaler"; then
    echo "✅ PASSED: default renders replicas, external renders neither replicas nor HPA, enabled renders HPA only"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: replicas/HPA rendering for autoscaling.enabled/external"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test 11: autoscaling.external on a StatefulSet, guard rails
echo ""
echo "Test: external on StatefulSet; enabled+external and string values fail"
echo "----------------------------------------"
r_sts=$(helm template t "$CHART_DIR" --set image.tag=test --set workloadKind=StatefulSet --set autoscaling.external=true 2>&1 || true)
if echo "$r_sts" | grep -q "kind: StatefulSet" && echo "$r_sts" | grep -q "serviceName:" \
   && ! echo "$r_sts" | grep -q "replicas:" \
   && ! helm template t "$CHART_DIR" --set image.tag=test --set autoscaling.enabled=true --set autoscaling.external=true >/dev/null 2>&1 \
   && ! helm template t "$CHART_DIR" --set image.tag=test --set-string autoscaling.external=false >/dev/null 2>&1; then
    echo "✅ PASSED: StatefulSet without replicas; mutually exclusive and non-boolean values rejected"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: external guard rails"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test 12: PDB maxUnavailable replaces minAvailable; unset/null keeps minAvailable
echo ""
echo "Test: PDB maxUnavailable (0.1.83)"
echo "----------------------------------------"
pdb_max=$(helm template test "$CHART_DIR" --set image.tag=test -f "$TEST_VALUES_DIR/12-pdb-max-unavailable.yaml" -s templates/pdb.yaml 2>&1)
pdb_zero=$(helm template test "$CHART_DIR" --set image.tag=test -f "$TEST_VALUES_DIR/12-pdb-max-unavailable.yaml" --set pdb.maxUnavailable=0 -s templates/pdb.yaml 2>&1)
pdb_min=$(helm template test "$CHART_DIR" --set image.tag=test --set pdb.enabled=true --set pdb.minAvailable=3 -s templates/pdb.yaml 2>&1)
pdb_nul=$(helm template test "$CHART_DIR" --set image.tag=test -f "$TEST_VALUES_DIR/12-pdb-max-unavailable.yaml" --set pdb.maxUnavailable=null -s templates/pdb.yaml 2>&1)
if echo "$pdb_max" | grep -q "maxUnavailable: 1" && ! echo "$pdb_max" | grep -q "minAvailable" \
   && echo "$pdb_zero" | grep -q "maxUnavailable: 0" && ! echo "$pdb_zero" | grep -q "minAvailable" \
   && echo "$pdb_min" | grep -q "minAvailable: 3" && ! echo "$pdb_min" | grep -q "maxUnavailable" \
   && echo "$pdb_nul" | grep -q "minAvailable: 4" && ! echo "$pdb_nul" | grep -q "maxUnavailable"; then
    echo "✅ PASSED: maxUnavailable (also 0) wins when set, minAvailable otherwise (also after null)"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: PDB rendering"
    echo "$pdb_max"; echo "$pdb_zero"; echo "$pdb_min"; echo "$pdb_nul"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Test 13: extraContainer follows the release image tag and reads named ConfigMap keys (0.1.84)
echo ""
echo "Test: extraContainer image tag + configMapKeys (0.1.84)"
echo "----------------------------------------"
extract_sidecar() {
    awk '/^        - name: agent-sidecar$/{f=1} f && /^        - name: / && !/agent-sidecar/{f=0} f'
}
ec=$(helm template test "$CHART_DIR" --set image.tag=1.50.7 -f "$TEST_VALUES_DIR/13-extra-container.yaml" -s templates/deployment.yaml 2>&1)
ec_sidecar=$(echo "$ec" | extract_sidecar)
ec_override=$(helm template test "$CHART_DIR" --set image.tag=1.50.7 --set extraContainer.image.tag=9.9.9 -f "$TEST_VALUES_DIR/13-extra-container.yaml" -s templates/deployment.yaml 2>&1)
ec_override_sidecar=$(echo "$ec_override" | extract_sidecar)
# Take the tag from the RENDERED main container, not from a literal, so the test also
# fails if the main container stops honouring --set image.tag.
ec_main_image=$(echo "$ec" | awk '/^        - name: test-base$/{f=1} f && /^          image: /{print; exit}')
ec_sidecar_image=$(echo "$ec_sidecar" | grep '^          image: ' | head -1)
ec_sidecar_tag=${ec_sidecar_image##*:}
ec_main_tag=${ec_main_image##*:}
if [ -n "$ec_main_tag" ] && [ "$ec_sidecar_tag" = "$ec_main_tag" ] \
   && [ "$(echo "$ec_sidecar" | grep -c 'configMapKeyRef:')" -eq 2 ] \
   && [ "$(echo "$ec_sidecar" | grep -c 'name: "docoperator"')" -eq 2 ] \
   && echo "$ec_sidecar" | grep -q 'key: "OPENAI_API_KEY"' \
   && echo "$ec_sidecar" | grep -q 'key: "OPENAI_API_URL"' \
   && [ "$(echo "$ec_sidecar" | grep -c '^          - name: ')" -eq 3 ] \
   && ! echo "$ec_sidecar" | grep -q 'envFrom' \
   && echo "$ec_override_sidecar" | grep -q '^          image: "example.com/docoperator:9.9.9"$'; then
    echo "✅ PASSED: sidecar tag '$ec_sidecar_tag' equals the main tag, env is exactly 3 entries with 2 configMapKeyRefs, explicit tag wins"
    PASSED_TESTS=$((PASSED_TESTS+1))
else
    echo "❌ FAILED: extraContainer tag/configMapKeys rendering (main tag '$ec_main_tag', sidecar tag '$ec_sidecar_tag')"
    echo "$ec_sidecar"
    echo "$ec_override_sidecar"
    FAILED_TESTS=$((FAILED_TESTS+1))
fi

# Summary
echo ""
echo "================================"
echo "Test Summary"
echo "================================"
echo "✅ Passed: $PASSED_TESTS"
echo "❌ Failed: $FAILED_TESTS"
echo ""

if [ $FAILED_TESTS -eq 0 ]; then
    echo "🎉 All tests passed successfully!"
    exit 0
else
    echo "⚠️  Some tests failed. Please review the output above."
    exit 1
fi