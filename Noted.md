# IT Service Desk Agent

## Business Scenario
You are an IT Service Desk Agent for a large organization. Your role involves providing technical support to employees, troubleshooting hardware and software issues, and ensuring that IT services are running smoothly. You are responsible for responding to service requests, resolving incidents, and escalating complex problems to higher-level support teams when necessary.

Company IT helpdesk is experiencing a high volume of service requests, and you are tasked with managing these requests efficiently while maintaining a high level of customer satisfaction. You will need to prioritize tasks, communicate effectively with users, and document all interactions in the ticketing system.

Create a IT Service desk Agnet to reduce ticket volumes for the support team.

## Example
* Why cannot I connect to the corporate VPN?
 - The IT Service Desk Agent should search the knowledge base and provides resolution steps. 
 - Raises a Jira Ticket if no resolution found
 - Notifies human agent via e-mail with ticket details.

## Agent Architecture
1. LLM for reasoning
2. System Prompt
3. Tools - Internal Data
4. Skills
5. Memory Short & Long Term
6. Observability - Logging, Metrics, Tracing
7. Agent Evaluation

![](image.png)

## AI Agent Harness
* Two approaches
  - Using Agentic Frameworks:
    1. LangChain
    2. CrewAI
    3. Stands Agents
  - Agent Harness managed
    1. Amazon Bedrock AgentCore Harness
* Code and Infrastructure that Orchestrates the LLM, tools, and skills to perform tasks autonomously.

# Build AWS Evals
* Session for evaluating the agent's performance and effectiveness in reducing ticket volumes.
  * goal success metrics:
    - Reduction in ticket volumes
    - Improved response times
    - Increased user satisfaction
* Trace the agent's interactions with users and measure the resolution rate, response time, and user satisfaction.
  * correctness
  * faithfulness
  * helpfulness
  * response relevance
  * harmfulness
* Span the evaluation across different types of service requests to ensure comprehensive assessment.
  * Tool selection accuracy
  * tool parameter accuracy
* Evalation Types
  * Batch Evaluation: Run a set of predefined service requests through the agent and measure its performance.
  * On-Demand Evaluation: Evaluate the agent's performance in real-time as it handles live service requests from users.
  * Online Evaluation: Continuously monitor the agent's performance and make adjustments as needed to improve its effectiveness.

# Observability & monitoring
* Check first if any issue with the APP Layer
* Monitor the agent layer for any errors or performance issues. Skills and tools should be monitored for availability and performance.
* Model layer should be monitored for response times, accuracy, and relevance of responses, raesoning cabalities. LLM Costs should be monitored to ensure that the agent is operating within budget constraints.

# AI Observability Framework
* Logging: Capture detailed logs of the agent's interactions, including user queries, responses, and any errors encountered.
* Metrics: Collect metrics on the agent's performance, such as response times, resolution rates,
* Tracing: Implement tracing to track the flow of requests through the agent's architecture, allowing for identification of bottlenecks or areas for improvement.
* Dashboard: Create a dashboard to visualize the agent's performance metrics and provide insights into its effectiveness in reducing ticket volumes.

# Monitoring Dimensions
* Reliability & Quality
* Cost
* Security & Compliance
