import unittest

import bench

CSV = '''"test","rps","avg_latency_ms","min_latency_ms","p50_latency_ms","p95_latency_ms","p99_latency_ms","max_latency_ms"
"SET","%s","0.9","0.1","%s","1.8","2.7","5.4"
'''


class BenchTest(unittest.TestCase):
    def test_table_takes_the_median_of_each_server(self):
        results = {}
        for server, runs in (("agc-redis-s", [(100, 0.5), (300, 0.9), (200, 0.7)]), ("Redis", [(400, 0.3)] * 3)):
            for rps, p50 in runs:
                for test, row in bench.parse_csv(CSV % (rps, p50)).items():
                    results.setdefault((server, "-c 50", test), []).append(row)
        self.assertEqual(
            bench.table(results, ["-c 50"], 3).splitlines()[2], "| SET | -c 50 | 200 | 400 | 0.50 | 0.700 | 0.300 |"
        )


if __name__ == "__main__":
    unittest.main()
