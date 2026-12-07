import { File, Paths } from 'expo-file-system';
import { StatusBar } from 'expo-status-bar';
import { useEffect, useState } from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';
import { createMMKV, Key, useMMKVKey, useMMKVString } from 'react-native-swiftmmkv';

import { runChecks, type CheckResult } from './checks';

const hookStore = createMMKV({ id: 'rn-e2e.hooks' });
const hookJsonKey = Key.json<{ count: number }>('hook.json', { default: { count: 0 } });

function HooksProbe({ onVerified }: { onVerified: (result: CheckResult) => void }) {
  const [label, setLabel] = useMMKVString('hook.label', hookStore);
  const [state, setState] = useMMKVKey(hookJsonKey, hookStore);

  useEffect(() => {
    hookStore.clearAll();
    setLabel('updated-via-hook');
    setState({ count: 7 });
  }, [setLabel, setState]);

  useEffect(() => {
    if (label === 'updated-via-hook' && state.count === 7) {
      onVerified({ name: 'React hooks (useMMKVString & useMMKVKey) update synchronously', passed: true });
    }
  }, [label, state, onVerified]);

  return null;
}

export default function App() {
  const [results, setResults] = useState<CheckResult[]>();
  const [hookResult, setHookResult] = useState<CheckResult>();

  useEffect(() => {
    setResults(runChecks());
  }, []);

  useEffect(() => {
    if (results !== undefined && hookResult !== undefined) {
      const combined = [...results, hookResult];
      try {
        const outFile = new File(Paths.document, 'e2e-results.json');
        outFile.write(JSON.stringify({ results: combined }, null, 2));
      } catch {
        // Ignore write error in manual preview environments.
      }
    }
  }, [results, hookResult]);

  const allResults = results && hookResult ? [...results, hookResult] : results;
  const failed = allResults?.filter((r) => !r.passed).length ?? 0;

  return (
    <View style={styles.container}>
      <HooksProbe onVerified={setHookResult} />
      <Text style={styles.title} testID="summary">
        {allResults === undefined
          ? 'Running…'
          : failed === 0
            ? `All ${allResults.length} checks passed`
            : `${failed} of ${allResults.length} checks failed`}
      </Text>
      <ScrollView>
        {allResults?.map((result) => (
          <View key={result.name} style={styles.row}>
            <Text style={styles.name}>
              {result.passed ? '✅' : '❌'} {result.name}
            </Text>
            {result.error !== undefined && <Text style={styles.error}>{result.error}</Text>}
          </View>
        ))}
      </ScrollView>
      <StatusBar style="auto" />
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#fff', paddingTop: 80, paddingHorizontal: 20 },
  title: { fontSize: 22, fontWeight: '600', marginBottom: 16 },
  row: { marginBottom: 12 },
  name: { fontSize: 16 },
  error: { fontSize: 13, color: '#b00020', marginTop: 4 },
});
